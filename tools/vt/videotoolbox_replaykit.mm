/* Scale ReplayKit SDR recordings and capture dimensions that exceed Iris encoder limits and log Photos save diagnostics. */
#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

extern "C" void iris_plugin_log(const char *format, ...);

namespace {

constexpr double kMaxIrisEncoderDimension = 1920.0;
constexpr double kMaxIrisEncoderPixels = 1920.0 * 1080.0;
IMP original_init;
IMP original_finish_handler;
IMP original_dealloc;
IMP original_setup_fig_capture;
IMP original_finish_and_save;
IMP original_export_library;
IMP original_export_async;
IMP original_show_alert_failed;
IMP original_ph_changes;
IMP original_ph_changes_wait;
IMP original_ph_create_video;
IMP original_ph_add_res_url;
IMP original_ph_auth_status;
IMP original_ph_auth_level;
pthread_mutex_t scaled_writer_lock = PTHREAD_MUTEX_INITIALIZER;
int active_scaled_writers;
char scaled_writer_tag;
pthread_mutex_t g_path_lock = PTHREAD_MUTEX_INITIALIZER;
char g_last_output_path[1024];

const char *extract_path_cstr(id obj)
{
    if (!obj) return nullptr;
    if ([obj isKindOfClass:[NSString class]]) {
        return [(NSString *)obj UTF8String];
    }
    if ([obj isKindOfClass:[NSURL class]]) {
        NSString *p = [(NSURL *)obj path];
        return p ? [p UTF8String] : nullptr;
    }
    return nullptr;
}

void save_last_output_path(const char *path)
{
    pthread_mutex_lock(&g_path_lock);
    if (path && path[0] != '\0') {
        size_t n = strlen(path);
        if (n >= sizeof(g_last_output_path)) n = sizeof(g_last_output_path) - 1;
        memcpy(g_last_output_path, path, n);
        g_last_output_path[n] = '\0';
    } else {
        g_last_output_path[0] = '\0';
    }
    pthread_mutex_unlock(&g_path_lock);
}

void copy_last_output_path(char *dst, size_t cap)
{
    if (cap == 0) return;
    pthread_mutex_lock(&g_path_lock);
    size_t n = strlen(g_last_output_path);
    if (n >= cap) n = cap - 1;
    memcpy(dst, g_last_output_path, n);
    dst[n] = '\0';
    pthread_mutex_unlock(&g_path_lock);
}

void format_stat_info(const char *path, char *buf, size_t cap)
{
    if (path && path[0] != '\0') {
        struct stat st;
        if (stat(path, &st) == 0) {
            snprintf(buf, cap, "size=%lld mode=%04o uid=%u gid=%u",
                (long long)st.st_size, (unsigned)(st.st_mode & 07777),
                (unsigned)st.st_uid, (unsigned)st.st_gid);
        } else {
            snprintf(buf, cap, "stat_errno=%d", errno);
        }
    } else {
        snprintf(buf, cap, "size=?");
    }
}

void log_nserror(const char *tag, const char *path, id err_obj)
{
    const char *p = (path && path[0] != '\0') ? path : "(unknown)";
    char sz_buf[96];
    format_stat_info(path, sz_buf, sizeof(sz_buf));

    if (!err_obj) {
        iris_plugin_log("iris_rk: %s path=%s %s err=nil\n", tag, p, sz_buf);
        return;
    }
    if (![err_obj isKindOfClass:[NSError class]]) {
        if ([err_obj isKindOfClass:[NSURL class]]) {
            const char *up = extract_path_cstr(err_obj);
            iris_plugin_log("iris_rk: %s path=%s %s url=%s\n", tag, p, sz_buf, up ? up : "(nil)");
        } else {
            const char *cname = object_getClassName(err_obj);
            iris_plugin_log("iris_rk: %s path=%s %s obj_class=%s\n", tag, p, sz_buf, cname ? cname : "?");
        }
        return;
    }
    NSError *err = (NSError *)err_obj;
    const char *dom = err.domain ? [err.domain UTF8String] : "?";
    const char *desc = err.localizedDescription ? [err.localizedDescription UTF8String] : "?";
    iris_plugin_log("iris_rk: %s path=%s %s err=%s:%ld (%s)\n",
        tag, p, sz_buf, dom ? dom : "?", (long)err.code, desc ? desc : "?");

    if (err.userInfo) {
        NSString *ui = [err.userInfo description];
        if (ui) {
            iris_plugin_log("iris_rk: %s userInfo=%.512s\n", tag, [ui UTF8String] ?: "?");
        }
        NSArray *multi = [err.userInfo objectForKey:@"NSMultipleUnderlyingErrorsKey"];
        if ([multi isKindOfClass:[NSArray class]]) {
            for (NSUInteger i = 0; i < multi.count && i < 4; i++) {
                id sub = [multi objectAtIndex:i];
                if ([sub isKindOfClass:[NSError class]]) {
                    NSError *se = (NSError *)sub;
                    iris_plugin_log("iris_rk: %s multi[%lu]=%s:%ld (%s)\n",
                        tag, (unsigned long)i,
                        se.domain ? [se.domain UTF8String] : "?", (long)se.code,
                        se.localizedDescription ? [se.localizedDescription UTF8String] : "?");
                }
            }
        }
    }

    id cur = err.userInfo ? [err.userInfo objectForKey:NSUnderlyingErrorKey] : nil;
    for (int depth = 1; cur && [cur isKindOfClass:[NSError class]] && depth <= 3; depth++) {
        NSError *uerr = (NSError *)cur;
        const char *udom = uerr.domain ? [uerr.domain UTF8String] : "?";
        const char *udesc = uerr.localizedDescription ? [uerr.localizedDescription UTF8String] : "?";
        iris_plugin_log("iris_rk: %s underlying[%d]=%s:%ld (%s)\n",
            tag, depth, udom ? udom : "?", (long)uerr.code, udesc ? udesc : "?");
        cur = uerr.userInfo ? [uerr.userInfo objectForKey:NSUnderlyingErrorKey] : nil;
    }
}

BOOL h264_encoder_available(void)
{
    BOOL available = NO;
    CFArrayRef encoders = nullptr;
    OSStatus status = VTCopyVideoEncoderList(nullptr, &encoders);
    if (status == noErr && encoders) {
        CFIndex count = CFArrayGetCount(encoders);
        for (CFIndex i = 0; i < count; i++) {
            CFDictionaryRef info = (CFDictionaryRef)CFArrayGetValueAtIndex(encoders, i);
            CFNumberRef codec = (CFNumberRef)CFDictionaryGetValue(info, kVTVideoEncoderList_CodecType);
            int32_t type = 0;
            CFStringRef encoder_id = (CFStringRef)CFDictionaryGetValue(info, kVTVideoEncoderList_EncoderID);
            if (codec && CFNumberGetValue(codec, kCFNumberSInt32Type, &type) &&
                (CMVideoCodecType)type == kCMVideoCodecType_H264 && encoder_id &&
                CFEqual(encoder_id, CFSTR("org.hackios.avc.iris"))) {
                available = YES;
                break;
            }
        }
    }
    if (encoders) CFRelease(encoders);
    return available;
}

BOOL fits_iris_encoder(CGSize size)
{
    return fmax(size.width, size.height) <= kMaxIrisEncoderDimension &&
        size.width * size.height <= kMaxIrisEncoderPixels;
}

CGSize scaled_size(CGSize size)
{
    if (fits_iris_encoder(size)) return size;
    double dimension_scale = kMaxIrisEncoderDimension / fmax(size.width, size.height);
    double pixel_scale = sqrt(kMaxIrisEncoderPixels / (size.width * size.height));
    double scale = fmin(1.0, fmin(dimension_scale, pixel_scale));
    double width = floor((size.width * scale + 0.00001) / 2.0) * 2.0;
    double height = floor((size.height * scale + 0.00001) / 2.0) * 2.0;
    return CGSizeMake(fmax(width, 2.0), fmax(height, 2.0));
}

BOOL adjust_writer_format(CGSize *size, id *codec, long setting)
{
    id input_codec = *codec;
    const char *in_c = [input_codec isKindOfClass:[NSString class]] ? [(NSString *)input_codec UTF8String] : "?";
    BOOL avail = h264_encoder_available();
    if (setting != 0 || fits_iris_encoder(*size) || !avail) {
        iris_plugin_log("iris_rk: RPMovieWriter keep %dx%d codec=%s setting=%ld iris_h264=%d\n",
            (int)size->width, (int)size->height, in_c ? in_c : "?", setting, avail ? 1 : 0);
        return NO;
    }
    if (![input_codec isEqualToString:@"hvc1"] &&
        ![input_codec isEqualToString:@"avc1"]) {
        iris_plugin_log("iris_rk: RPMovieWriter skip %dx%d codec=%s\n",
            (int)size->width, (int)size->height, in_c ? in_c : "?");
        return NO;
    }
    CGSize in_sz = *size;
    *codec = @"avc1";
    *size = scaled_size(*size);
    iris_plugin_log("iris_rk: RPMovieWriter rewrite %dx%d %s -> %dx%d avc1\n",
        (int)in_sz.width, (int)in_sz.height, in_c ? in_c : "?",
        (int)size->width, (int)size->height);
    return YES;
}

void track_scaled_writer(id writer)
{
    if (!writer) return;
    pthread_mutex_lock(&scaled_writer_lock);
    if (!objc_getAssociatedObject(writer, &scaled_writer_tag)) {
        objc_setAssociatedObject(writer, &scaled_writer_tag, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __atomic_fetch_add(&active_scaled_writers, 1, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&scaled_writer_lock);
}

void release_scaled_writer(id writer)
{
    if (!writer) return;
    pthread_mutex_lock(&scaled_writer_lock);
    if (objc_getAssociatedObject(writer, &scaled_writer_tag)) {
        objc_setAssociatedObject(writer, &scaled_writer_tag, nil, OBJC_ASSOCIATION_ASSIGN);
        __atomic_fetch_sub(&active_scaled_writers, 1, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&scaled_writer_lock);
}

void schedule_post_export_stat(const char *path_c)
{
    if (!path_c || path_c[0] == '\0') return;
    char *pdup = strdup(path_c);
    if (!pdup) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3LL * NSEC_PER_SEC),
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            char sz_buf[96];
            format_stat_info(pdup, sz_buf, sizeof(sz_buf));
            iris_plugin_log("iris_rk: post-export stat(+3s) path=%s %s\n", pdup, sz_buf);
            free(pdup);
        });
}

void install_ph_hooks(void);

id replaced_init(id self, SEL _cmd, CGSize size, id output_path, id codec,
    unsigned int audio_codec, long setting)
{
    const char *path_c = extract_path_cstr(output_path);
    save_last_output_path(path_c);
    const char *in_c = [codec isKindOfClass:[NSString class]] ? [(NSString *)codec UTF8String] : "?";
    iris_plugin_log("iris_rk: RPMovieWriter init path=%s %dx%d codec=%s audio=%u setting=%ld\n",
        path_c ? path_c : "(nil)", (int)size.width, (int)size.height,
        in_c ? in_c : "?", audio_codec, setting);
    BOOL scaled = adjust_writer_format(&size, &codec, setting);
    id writer = ((id (*)(id, SEL, CGSize, id, id, unsigned int, long))original_init)(
        self, _cmd, size, output_path, codec, audio_codec, setting);
    if (scaled && writer) {
        track_scaled_writer(writer);
    }
    return writer;
}

void replaced_finish_handler(id self, SEL _cmd, id handler)
{
    release_scaled_writer(self);
    char path_copy[1024];
    char sz_buf[96];
    copy_last_output_path(path_copy, sizeof(path_copy));
    format_stat_info(path_copy, sz_buf, sizeof(sz_buf));
    iris_plugin_log("iris_rk: finishWritingWithHandler enter path=%s %s has_cb=%d\n",
        path_copy[0] ? path_copy : "(unknown)", sz_buf, handler ? 1 : 0);
    ((void (*)(id, SEL, id))original_finish_handler)(self, _cmd, handler);
}

void replaced_dealloc(id self, SEL _cmd)
{
    release_scaled_writer(self);
    ((void (*)(id, SEL))original_dealloc)(self, _cmd);
}

id replaced_setup_fig_capture(id self, SEL _cmd, int capture_type, CGSize window_size,
    id context_ids, BOOL system_capture)
{
    if (system_capture &&
        __atomic_load_n(&active_scaled_writers, __ATOMIC_ACQUIRE) > 0 &&
        !fits_iris_encoder(window_size) &&
        h264_encoder_available()) {
        CGSize orig = window_size;
        window_size = scaled_size(window_size);
        iris_plugin_log("iris_rk: setupFigCapture scale %dx%d -> %dx%d\n",
            (int)orig.width, (int)orig.height, (int)window_size.width, (int)window_size.height);
    }
    return ((id (*)(id, SEL, int, CGSize, id, BOOL))original_setup_fig_capture)(
        self, _cmd, capture_type, window_size, context_ids, system_capture);
}

void replaced_finish_and_save(id self, SEL _cmd, id session_id, BOOL mix_audio, id handler)
{
    char path_copy[1024];
    char sz_buf[96];
    copy_last_output_path(path_copy, sizeof(path_copy));
    format_stat_info(path_copy, sz_buf, sizeof(sz_buf));
    const char *sid = [session_id isKindOfClass:[NSString class]] ? [(NSString *)session_id UTF8String] : "?";
    iris_plugin_log("iris_rk: finishAndSave enter sid=%s mix=%d path=%s %s has_cb=%d\n",
        sid ? sid : "?", mix_audio ? 1 : 0,
        path_copy[0] ? path_copy : "(unknown)", sz_buf, handler ? 1 : 0);
    ((void (*)(id, SEL, id, BOOL, id))original_finish_and_save)(self, _cmd, session_id, mix_audio, handler);
}

void log_video_compat(const char *path_c)
{
    if (!path_c || path_c[0] == '\0') return;
    typedef BOOL (*compat_fn)(NSString *);
    compat_fn fn = (compat_fn)dlsym(RTLD_DEFAULT, "UIVideoAtPathIsCompatibleWithSavedPhotosAlbum");
    int r_ok = (access(path_c, R_OK) == 0) ? 1 : 0;
    NSString *ns = [NSString stringWithUTF8String:path_c];
    if (fn) {
        BOOL compat = ns ? fn(ns) : NO;
        iris_plugin_log("iris_rk: pre-export check path=%s r_ok=%d ui_video_compat=%d\n",
            path_c, r_ok, compat ? 1 : 0);
    } else {
        iris_plugin_log("iris_rk: pre-export check path=%s r_ok=%d ui_video_compat=nosym\n",
            path_c, r_ok);
    }
    Class url_asset_cls = objc_getClass("AVURLAsset");
    if (url_asset_cls && ns) {
        NSURL *u = [NSURL fileURLWithPath:ns];
        SEL sel_new = sel_registerName("URLAssetWithURL:options:");
        if (u && [url_asset_cls respondsToSelector:sel_new]) {
            id asset = ((id (*)(id, SEL, id, id))objc_msgSend)(url_asset_cls, sel_new, u, nil);
            if (asset) {
                BOOL playable = [asset respondsToSelector:sel_registerName("isPlayable")] ?
                    ((BOOL (*)(id, SEL))objc_msgSend)(asset, sel_registerName("isPlayable")) : NO;
                NSArray *tracks = [asset respondsToSelector:sel_registerName("tracks")] ?
                    ((NSArray *(*)(id, SEL))objc_msgSend)(asset, sel_registerName("tracks")) : nil;
                CMTime dur = [asset respondsToSelector:sel_registerName("duration")] ?
                    ((CMTime (*)(id, SEL))objc_msgSend)(asset, sel_registerName("duration")) : kCMTimeInvalid;
                double dur_s = CMTIME_IS_NUMERIC(dur) ? CMTimeGetSeconds(dur) : -1.0;
                iris_plugin_log("iris_rk: AVURLAsset playable=%d dur=%.3fs tracks=%lu\n",
                    playable ? 1 : 0, dur_s, (unsigned long)(tracks ? tracks.count : 0));
            }
        }
    }
}

void replaced_export_library(id self, SEL _cmd, id url, id handler)
{
    install_ph_hooks();
    const char *path_c = extract_path_cstr(url);
    if (path_c) save_last_output_path(path_c);
    char sz_buf[96];
    format_stat_info(path_c, sz_buf, sizeof(sz_buf));
    iris_plugin_log("iris_rk: exportVideoToPhotosLibrary enter path=%s %s has_cb=%d\n",
        path_c ? path_c : "(nil)", sz_buf, handler ? 1 : 0);
    log_video_compat(path_c);
    schedule_post_export_stat(path_c);
    ((void (*)(id, SEL, id, id))original_export_library)(self, _cmd, url, handler);
}

void replaced_export_async(id self, SEL _cmd, id url, BOOL mix_audio, id handler)
{
    install_ph_hooks();
    const char *path_c = extract_path_cstr(url);
    if (path_c) save_last_output_path(path_c);
    char sz_buf[96];
    format_stat_info(path_c, sz_buf, sizeof(sz_buf));
    iris_plugin_log("iris_rk: exportVideoToPhotosAsync enter path=%s %s mix=%d has_cb=%d\n",
        path_c ? path_c : "(nil)", sz_buf, mix_audio ? 1 : 0, handler ? 1 : 0);
    ((void (*)(id, SEL, id, BOOL, id))original_export_async)(self, _cmd, url, mix_audio, handler);
}

BOOL replaced_show_alert_failed(id self, SEL _cmd, id err)
{
    char path_copy[1024];
    copy_last_output_path(path_copy, sizeof(path_copy));
    log_nserror("showAlertFailedSaveToPhotos", path_copy, err);
    return ((BOOL (*)(id, SEL, id))original_show_alert_failed)(self, _cmd, err);
}

void replaced_ph_changes(id self, SEL _cmd, id change_block, id completion)
{
    typedef void (*orig_fn)(id, SEL, id, id);
    void (^orig_copy)(BOOL, NSError *) = completion ? [(void (^)(BOOL, NSError *))completion copy] : nil;
    void (^wrapped)(BOOL, NSError *) = [^(BOOL ok, NSError *err) {
        char path_copy[1024];
        copy_last_output_path(path_copy, sizeof(path_copy));
        iris_plugin_log("iris_rk: PHPhotoLibrary performChanges ok=%d\n", ok ? 1 : 0);
        if (!ok || err) {
            log_nserror("PHPhotoLibrary.performChanges", path_copy, err);
        }
        if (orig_copy) {
            orig_copy(ok, err);
        }
    } copy];
    [orig_copy release];
    ((orig_fn)original_ph_changes)(self, _cmd, change_block, wrapped);
    [wrapped release];
}

BOOL replaced_ph_changes_wait(id self, SEL _cmd, id change_block, NSError **error_out)
{
    static __thread int in_fallback = 0;
    typedef BOOL (*orig_fn)(id, SEL, id, NSError **);
    NSError *local_err = nil;
    NSError **ptr = error_out ? error_out : &local_err;
    BOOL ok = ((orig_fn)original_ph_changes_wait)(self, _cmd, change_block, ptr);
    char path_copy[1024];
    copy_last_output_path(path_copy, sizeof(path_copy));
    iris_plugin_log("iris_rk: PHPhotoLibrary performChangesAndWait ok=%d (fb=%d)\n", ok ? 1 : 0, in_fallback);
    if (!ok || *ptr) {
        log_nserror("PHPhotoLibrary.performChangesAndWait", path_copy, *ptr);
    }
    if (!ok && !in_fallback && *ptr &&
        [(*ptr).domain isEqualToString:@"PHPhotosErrorDomain"] && (*ptr).code == 3302 &&
        path_copy[0] != '\0' && access(path_copy, R_OK) == 0) {
        Class req_cls = objc_getClass("PHAssetChangeRequest");
        SEL sel_vid = sel_registerName("creationRequestForAssetFromVideoAtFileURL:");
        NSURL *file_url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path_copy]];
        if (req_cls && file_url && [req_cls respondsToSelector:sel_vid]) {
            in_fallback = 1;
            NSError *fb_err = nil;
            void (^fb_block)(void) = ^{
                ((id (*)(id, SEL, id))objc_msgSend)(req_cls, sel_vid, file_url);
            };
            BOOL fb_ok = ((orig_fn)original_ph_changes_wait)(self, _cmd, fb_block, &fb_err);
            in_fallback = 0;
            iris_plugin_log("iris_rk: fallback creationRequestForAssetFromVideoAtFileURL ok=%d\n", fb_ok ? 1 : 0);
            if (!fb_ok || fb_err) {
                log_nserror("PHPhotoLibrary.fallback", path_copy, fb_err);
            }
            if (fb_ok) {
                *ptr = nil;
                return YES;
            }
        }
    }
    return ok;
}

void replaced_ph_add_res_url(id self, SEL _cmd, long rtype, id file_url, id options)
{
    typedef void (*orig_fn)(id, SEL, long, id, id);
    const char *path_c = extract_path_cstr(file_url);
    BOOL should_move = NO;
    const char *uti = "?";
    if (options) {
        if ([options respondsToSelector:sel_registerName("shouldMoveFile")]) {
            should_move = ((BOOL (*)(id, SEL))objc_msgSend)(options, sel_registerName("shouldMoveFile"));
        }
        if ([options respondsToSelector:sel_registerName("uniformTypeIdentifier")]) {
            id u = ((id (*)(id, SEL))objc_msgSend)(options, sel_registerName("uniformTypeIdentifier"));
            if ([u isKindOfClass:[NSString class]]) uti = [(NSString *)u UTF8String] ?: "?";
        }
    }
    iris_plugin_log("iris_rk: PHAssetCreationRequest addResource type=%ld path=%s move=%d uti=%s\n",
        rtype, path_c ? path_c : "(nil)", should_move ? 1 : 0, uti);
    ((orig_fn)original_ph_add_res_url)(self, _cmd, rtype, file_url, options);
}

id replaced_ph_create_video(id self, SEL _cmd, id url)
{
    typedef id (*orig_fn)(id, SEL, id);
    const char *path_c = extract_path_cstr(url);
    id req = ((orig_fn)original_ph_create_video)(self, _cmd, url);
    iris_plugin_log("iris_rk: PHAssetChangeRequest createFromVideo path=%s -> %s\n",
        path_c ? path_c : "(nil)", req ? object_getClassName(req) : "nil");
    return req;
}

long replaced_ph_auth_status(id self, SEL _cmd)
{
    typedef long (*orig_fn)(id, SEL);
    long st = ((orig_fn)original_ph_auth_status)(self, _cmd);
    iris_plugin_log("iris_rk: PHPhotoLibrary authorizationStatus -> %ld\n", st);
    return st;
}

long replaced_ph_auth_level(id self, SEL _cmd, long level)
{
    typedef long (*orig_fn)(id, SEL, long);
    long st = ((orig_fn)original_ph_auth_level)(self, _cmd, level);
    iris_plugin_log("iris_rk: PHPhotoLibrary authorizationStatusForAccessLevel(%ld) -> %ld\n", level, st);
    return st;
}

bool hook_checked(const char *label, Class cls, const char *sel_name, unsigned int want_args,
    const char *want_enc, bool want_block, IMP *orig_out, IMP replacement)
{
    if (!cls || *orig_out) return (*orig_out != nullptr);
    SEL sel = sel_registerName(sel_name);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        iris_plugin_log("iris_rk: hook %s %s missing\n", label, sel_name);
        return false;
    }
    unsigned int nargs = method_getNumberOfArguments(m);
    const char *enc = method_getTypeEncoding(m);
    if (nargs != want_args ||
        (want_enc && (!enc || strcmp(enc, want_enc) != 0)) ||
        (want_block && (!enc || strstr(enc, "@?") == nullptr))) {
        iris_plugin_log("iris_rk: hook %s %s skip sig nargs=%u enc=%s\n",
            label, sel_name, nargs, enc ? enc : "?");
        return false;
    }
    *orig_out = method_getImplementation(m);
    method_setImplementation(m, replacement);
    iris_plugin_log("iris_rk: hook %s %s installed [%s]\n", label, sel_name, enc ? enc : "?");
    return true;
}

void install_ph_hooks(void)
{
    Class ph = objc_getClass("PHPhotoLibrary");
    if (ph) {
        hook_checked("-[PHPhotoLibrary]", ph,
            "performChanges:completionHandler:", 4, "v32@0:8@?16@?24", true,
            &original_ph_changes, (IMP)replaced_ph_changes);
        hook_checked("-[PHPhotoLibrary]", ph,
            "performChangesAndWait:error:", 4, "B32@0:8@?16^@24", true,
            &original_ph_changes_wait, (IMP)replaced_ph_changes_wait);
        Class ph_meta = object_getClass((id)ph);
        if (ph_meta) {
            hook_checked("+[PHPhotoLibrary]", ph_meta,
                "authorizationStatus", 2, "q16@0:8", false,
                &original_ph_auth_status, (IMP)replaced_ph_auth_status);
            hook_checked("+[PHPhotoLibrary]", ph_meta,
                "authorizationStatusForAccessLevel:", 3, "q24@0:8q16", false,
                &original_ph_auth_level, (IMP)replaced_ph_auth_level);
        }
    }
    Class req = objc_getClass("PHAssetChangeRequest");
    if (req) {
        Class req_meta = object_getClass((id)req);
        if (req_meta) {
            hook_checked("+[PHAssetChangeRequest]", req_meta,
                "creationRequestForAssetFromVideoAtFileURL:", 3, "@24@0:8@16", false,
                &original_ph_create_video, (IMP)replaced_ph_create_video);
        }
    }
    Class creq = objc_getClass("PHAssetCreationRequest");
    if (creq) {
        hook_checked("-[PHAssetCreationRequest]", creq,
            "addResourceWithType:fileURL:options:", 5, "v40@0:8q16@24@32", false,
            &original_ph_add_res_url, (IMP)replaced_ph_add_res_url);
    }
}

void install_save_hooks(Class mw_cls)
{
    hook_checked("-[RPMovieWriter]", mw_cls,
        "finishWritingWithHandler:", 3, nullptr, true, &original_finish_handler, (IMP)replaced_finish_handler);
    hook_checked("-[RPMovieWriter]", mw_cls,
        "dealloc", 2, nullptr, false, &original_dealloc, (IMP)replaced_dealloc);
    hook_checked("-[RPMovieWriter]", mw_cls,
        "finishWritingAndSaveToCameraRollWithSessionID:mixAudioTracks:handler:", 5, nullptr, true,
        &original_finish_and_save, (IMP)replaced_finish_and_save);

    Class capture_cls = objc_getClass("RPScreenCaptureManagerIOS");
    if (capture_cls) {
        hook_checked("-[RPScreenCaptureManagerIOS]", capture_cls,
            "setupFigCaptureForIOSWithCaptureType:windowSize:contextIDs:systemCapture:", 6, nullptr, false,
            &original_setup_fig_capture, (IMP)replaced_setup_fig_capture);
    }

    Class pu_cls = objc_getClass("RPPhotosUtility");
    Class pu_meta = pu_cls ? object_getClass((id)pu_cls) : nullptr;
    if (pu_meta) {
        hook_checked("+[RPPhotosUtility]", pu_meta,
            "exportVideoToPhotosLibrary:completionHandler:", 4, nullptr, true,
            &original_export_library, (IMP)replaced_export_library);
        hook_checked("+[RPPhotosUtility]", pu_meta,
            "exportVideoToPhotosAsynchronously:mixAudioTracks:completionHandler:", 5, nullptr, true,
            &original_export_async, (IMP)replaced_export_async);
        hook_checked("+[RPPhotosUtility]", pu_meta,
            "showAlertFailedSaveToPhotosWithError:", 3, nullptr, false,
            &original_show_alert_failed, (IMP)replaced_show_alert_failed);
    } else {
        iris_plugin_log("iris_rk: RPPhotosUtility metaclass not found\n");
    }
    install_ph_hooks();
}

void install_hook(void)
{
    static int attempts;
    Class cls = objc_getClass("RPMovieWriter");
    SEL selector = sel_registerName("initWithWindowSize:outputPath:videoCodecType:audioCodecType:assetWriterSetting:");
    Method method = cls ? class_getInstanceMethod(cls, selector) : nullptr;
    if (method) {
        original_init = method_getImplementation(method);
        method_setImplementation(method, (IMP)replaced_init);
        iris_plugin_log("iris_rk: RPMovieWriter hook installed (attempts=%d)\n", attempts);
        install_save_hooks(cls);
        return;
    }
    if (++attempts >= 50) {
        iris_plugin_log("iris_rk: RPMovieWriter not found after %d attempts\n", attempts);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100LL * NSEC_PER_MSEC),
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            install_hook();
        });
}

__attribute__((constructor)) void replaykit_encoder_init(void)
{
    if (strcmp(getprogname(), "replayd") != 0) return;
    install_hook();
}

}
