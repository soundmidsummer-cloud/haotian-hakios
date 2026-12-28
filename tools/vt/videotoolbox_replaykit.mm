/* Scale ReplayKit SDR recordings that exceed the Iris encoder limits and log save failures. */
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <objc/runtime.h>
#include <Block.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

extern "C" void iris_plugin_log(const char *format, ...);

namespace {

constexpr double kMaxIrisEncoderDimension = 1920.0;
constexpr double kMaxIrisEncoderPixels = 1920.0 * 1080.0;
IMP original_init;
IMP original_finish_handler;
IMP original_finish_and_save;
IMP original_export_library;
IMP original_export_async;
IMP original_show_alert_failed;
pthread_mutex_t g_path_lock = PTHREAD_MUTEX_INITIALIZER;
char g_last_output_path[1024];

typedef void (^ErrorCompletionHandler)(NSError *);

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

void log_nserror(const char *tag, const char *path, NSError *err)
{
    const char *p = (path && path[0] != '\0') ? path : "(unknown)";
    char sz_buf[48];
    if (path && path[0] != '\0') {
        struct stat st;
        if (stat(path, &st) == 0) {
            snprintf(sz_buf, sizeof(sz_buf), "size=%lld", (long long)st.st_size);
        } else {
            snprintf(sz_buf, sizeof(sz_buf), "stat_errno=%d", errno);
        }
    } else {
        snprintf(sz_buf, sizeof(sz_buf), "size=?");
    }

    if (!err) {
        iris_plugin_log("iris_rk: %s path=%s %s err=nil\n", tag, p, sz_buf);
        return;
    }
    const char *dom = err.domain ? [err.domain UTF8String] : "?";
    const char *desc = err.localizedDescription ? [err.localizedDescription UTF8String] : "?";
    iris_plugin_log("iris_rk: %s path=%s %s err=%s:%ld (%s)\n",
        tag, p, sz_buf, dom ? dom : "?", (long)err.code, desc ? desc : "?");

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

void adjust_writer_format(CGSize *size, id *codec, long setting)
{
    id input_codec = *codec;
    const char *in_c = [input_codec isKindOfClass:[NSString class]] ? [(NSString *)input_codec UTF8String] : "?";
    BOOL avail = h264_encoder_available();
    if (setting != 0 || fits_iris_encoder(*size) || !avail) {
        iris_plugin_log("iris_rk: RPMovieWriter keep %dx%d codec=%s setting=%ld iris_h264=%d\n",
            (int)size->width, (int)size->height, in_c ? in_c : "?", setting, avail ? 1 : 0);
        return;
    }
    if (![input_codec isEqualToString:@"hvc1"] &&
        ![input_codec isEqualToString:@"avc1"]) {
        iris_plugin_log("iris_rk: RPMovieWriter skip %dx%d codec=%s\n",
            (int)size->width, (int)size->height, in_c ? in_c : "?");
        return;
    }
    CGSize in_sz = *size;
    *codec = @"avc1";
    *size = scaled_size(*size);
    iris_plugin_log("iris_rk: RPMovieWriter rewrite %dx%d %s -> %dx%d avc1\n",
        (int)in_sz.width, (int)in_sz.height, in_c ? in_c : "?",
        (int)size->width, (int)size->height);
}

struct WrapCtx {
    char tag[64];
    char path[1024];
    void *cb_raw;
};

pthread_mutex_t g_wrap_lock = PTHREAD_MUTEX_INITIALIZER;
WrapCtx g_wrap_ring[16];
unsigned int g_wrap_next;

WrapCtx *alloc_wrap_ctx(const char *tag, const char *path_c, id handler)
{
    pthread_mutex_lock(&g_wrap_lock);
    WrapCtx *ctx = &g_wrap_ring[g_wrap_next & 15u];
    g_wrap_next++;
    void *stale = __sync_lock_test_and_set(&ctx->cb_raw, (void *)0);
    if (stale) {
        _Block_release(stale);
    }
    if (tag && tag[0] != '\0') {
        size_t tn = strlen(tag);
        if (tn >= sizeof(ctx->tag)) tn = sizeof(ctx->tag) - 1;
        memcpy(ctx->tag, tag, tn);
        ctx->tag[tn] = '\0';
    } else {
        ctx->tag[0] = '\0';
    }
    if (path_c && path_c[0] != '\0') {
        size_t pn = strlen(path_c);
        if (pn >= sizeof(ctx->path)) pn = sizeof(ctx->path) - 1;
        memcpy(ctx->path, path_c, pn);
        ctx->path[pn] = '\0';
    } else {
        copy_last_output_path(ctx->path, sizeof(ctx->path));
    }
    if (handler) {
        ctx->cb_raw = _Block_copy((const void *)handler);
    }
    pthread_mutex_unlock(&g_wrap_lock);
    return ctx;
}

void finish_wrap_ctx(WrapCtx *ctx, NSError *err)
{
    log_nserror(ctx->tag, ctx->path, err);
    void *raw = __sync_lock_test_and_set(&ctx->cb_raw, (void *)0);
    if (raw) {
        ((ErrorCompletionHandler)raw)(err);
        _Block_release(raw);
    }
}

id replaced_init(id self, SEL _cmd, CGSize size, id output_path, id codec,
    unsigned int audio_codec, long setting)
{
    const char *path_c = extract_path_cstr(output_path);
    save_last_output_path(path_c);
    const char *in_c = [codec isKindOfClass:[NSString class]] ? [(NSString *)codec UTF8String] : "?";
    iris_plugin_log("iris_rk: RPMovieWriter init path=%s %dx%d codec=%s audio=%u setting=%ld\n",
        path_c ? path_c : "(nil)", (int)size.width, (int)size.height,
        in_c ? in_c : "?", audio_codec, setting);
    adjust_writer_format(&size, &codec, setting);
    return ((id (*)(id, SEL, CGSize, id, id, unsigned int, long))original_init)(
        self, _cmd, size, output_path, codec, audio_codec, setting);
}

void replaced_finish_handler(id self, SEL _cmd, id handler)
{
    char path_copy[1024];
    copy_last_output_path(path_copy, sizeof(path_copy));
    iris_plugin_log("iris_rk: finishWritingWithHandler enter path=%s has_cb=%d\n",
        path_copy[0] ? path_copy : "(unknown)", handler ? 1 : 0);
    WrapCtx *ctx = alloc_wrap_ctx("finishWritingWithHandler", path_copy, handler);
    ErrorCompletionHandler wrapped = ^(NSError *err) {
        finish_wrap_ctx(ctx, err);
    };
    ((void (*)(id, SEL, id))original_finish_handler)(self, _cmd, wrapped);
}

void replaced_finish_and_save(id self, SEL _cmd, id session_id, BOOL mix_audio, id handler)
{
    char path_copy[1024];
    copy_last_output_path(path_copy, sizeof(path_copy));
    const char *sid = [session_id isKindOfClass:[NSString class]] ? [(NSString *)session_id UTF8String] : "?";
    iris_plugin_log("iris_rk: finishAndSave enter sid=%s mix=%d path=%s has_cb=%d\n",
        sid ? sid : "?", mix_audio ? 1 : 0,
        path_copy[0] ? path_copy : "(unknown)", handler ? 1 : 0);
    WrapCtx *ctx = alloc_wrap_ctx("finishAndSave", path_copy, handler);
    ErrorCompletionHandler wrapped = ^(NSError *err) {
        finish_wrap_ctx(ctx, err);
    };
    ((void (*)(id, SEL, id, BOOL, id))original_finish_and_save)(self, _cmd, session_id, mix_audio, wrapped);
}

void replaced_export_library(id self, SEL _cmd, id url, id handler)
{
    const char *path_c = extract_path_cstr(url);
    if (path_c) save_last_output_path(path_c);
    char sz_buf[48];
    if (path_c && path_c[0] != '\0') {
        struct stat st;
        if (stat(path_c, &st) == 0) {
            snprintf(sz_buf, sizeof(sz_buf), "size=%lld", (long long)st.st_size);
        } else {
            snprintf(sz_buf, sizeof(sz_buf), "stat_errno=%d", errno);
        }
    } else {
        snprintf(sz_buf, sizeof(sz_buf), "size=?");
    }
    iris_plugin_log("iris_rk: exportVideoToPhotosLibrary enter path=%s %s has_cb=%d\n",
        path_c ? path_c : "(nil)", sz_buf, handler ? 1 : 0);
    WrapCtx *ctx = alloc_wrap_ctx("exportVideoToPhotosLibrary", path_c, handler);
    ErrorCompletionHandler wrapped = ^(NSError *err) {
        finish_wrap_ctx(ctx, err);
    };
    ((void (*)(id, SEL, id, id))original_export_library)(self, _cmd, url, wrapped);
}

void replaced_export_async(id self, SEL _cmd, id url, BOOL mix_audio, id handler)
{
    const char *path_c = extract_path_cstr(url);
    if (path_c) save_last_output_path(path_c);
    char sz_buf[48];
    if (path_c && path_c[0] != '\0') {
        struct stat st;
        if (stat(path_c, &st) == 0) {
            snprintf(sz_buf, sizeof(sz_buf), "size=%lld", (long long)st.st_size);
        } else {
            snprintf(sz_buf, sizeof(sz_buf), "stat_errno=%d", errno);
        }
    } else {
        snprintf(sz_buf, sizeof(sz_buf), "size=?");
    }
    iris_plugin_log("iris_rk: exportVideoToPhotosAsync enter path=%s %s mix=%d has_cb=%d\n",
        path_c ? path_c : "(nil)", sz_buf, mix_audio ? 1 : 0, handler ? 1 : 0);
    WrapCtx *ctx = alloc_wrap_ctx("exportVideoToPhotosAsync", path_c, handler);
    ErrorCompletionHandler wrapped = ^(NSError *err) {
        finish_wrap_ctx(ctx, err);
    };
    ((void (*)(id, SEL, id, BOOL, id))original_export_async)(self, _cmd, url, mix_audio, wrapped);
}

BOOL replaced_show_alert_failed(id self, SEL _cmd, NSError *err)
{
    char path_copy[1024];
    copy_last_output_path(path_copy, sizeof(path_copy));
    log_nserror("showAlertFailedSaveToPhotos", path_copy, err);
    return ((BOOL (*)(id, SEL, NSError *))original_show_alert_failed)(self, _cmd, err);
}

bool hook_checked(const char *label, Class cls, const char *sel_name, unsigned int want_args, bool want_block, IMP *orig_out, IMP replacement)
{
    if (!cls) return false;
    SEL sel = sel_registerName(sel_name);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        iris_plugin_log("iris_rk: hook %s %s missing\n", label, sel_name);
        return false;
    }
    unsigned int nargs = method_getNumberOfArguments(m);
    const char *enc = method_getTypeEncoding(m);
    if (nargs != want_args || (want_block && (!enc || strstr(enc, "@?") == nullptr))) {
        iris_plugin_log("iris_rk: hook %s %s skip sig nargs=%u enc=%s\n",
            label, sel_name, nargs, enc ? enc : "?");
        return false;
    }
    *orig_out = method_getImplementation(m);
    method_setImplementation(m, replacement);
    iris_plugin_log("iris_rk: hook %s %s installed [%s]\n", label, sel_name, enc ? enc : "?");
    return true;
}

void install_save_hooks(Class mw_cls)
{
    hook_checked("-[RPMovieWriter]", mw_cls,
        "finishWritingWithHandler:", 3, true, &original_finish_handler, (IMP)replaced_finish_handler);
    hook_checked("-[RPMovieWriter]", mw_cls,
        "finishWritingAndSaveToCameraRollWithSessionID:mixAudioTracks:handler:", 5, true, &original_finish_and_save, (IMP)replaced_finish_and_save);

    Class pu_cls = objc_getClass("RPPhotosUtility");
    Class pu_meta = pu_cls ? object_getClass((id)pu_cls) : nullptr;
    if (!pu_meta) {
        iris_plugin_log("iris_rk: RPPhotosUtility metaclass not found\n");
        return;
    }
    hook_checked("+[RPPhotosUtility]", pu_meta,
        "exportVideoToPhotosLibrary:completionHandler:", 4, true, &original_export_library, (IMP)replaced_export_library);
    hook_checked("+[RPPhotosUtility]", pu_meta,
        "exportVideoToPhotosAsynchronously:mixAudioTracks:completionHandler:", 5, true, &original_export_async, (IMP)replaced_export_async);
    hook_checked("+[RPPhotosUtility]", pu_meta,
        "showAlertFailedSaveToPhotosWithError:", 3, false, &original_show_alert_failed, (IMP)replaced_show_alert_failed);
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
