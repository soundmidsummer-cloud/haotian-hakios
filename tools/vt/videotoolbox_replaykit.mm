/* Scale ReplayKit SDR recordings that exceed the Iris encoder limits. */
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <objc/runtime.h>
#include <Block.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

extern "C" void iris_plugin_log(const char *format, ...);

namespace {

constexpr double kMaxIrisEncoderDimension = 1920.0;
constexpr double kMaxIrisEncoderPixels = 1920.0 * 1080.0;
IMP original_init;
IMP original_finish_writing;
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

typedef void (^FinishWritingHandler)(NSError *);

void replaced_finish_writing(id self, SEL _cmd, id handler)
{
    char path_copy[1024];
    copy_last_output_path(path_copy, sizeof(path_copy));
    iris_plugin_log("iris_rk: RPMovieWriter finishWriting enter path=%s has_cb=%d\n",
        path_copy[0] ? path_copy : "(unknown)", handler ? 1 : 0);

    if (!handler) {
        ((void (*)(id, SEL, id))original_finish_writing)(self, _cmd, nil);
        return;
    }

    __block FinishWritingHandler pending = (FinishWritingHandler)Block_copy((FinishWritingHandler)handler);
    FinishWritingHandler wrapped = ^(NSError *err) {
        char done_path[1024];
        copy_last_output_path(done_path, sizeof(done_path));
        if (done_path[0] != '\0') {
            struct stat st;
            if (stat(done_path, &st) == 0) {
                if (err) {
                    const char *dom = err.domain ? [err.domain UTF8String] : "?";
                    const char *desc = err.localizedDescription ? [err.localizedDescription UTF8String] : "?";
                    iris_plugin_log("iris_rk: finishWriting done path=%s size=%lld err=%s:%ld (%s)\n",
                        done_path, (long long)st.st_size, dom ? dom : "?", (long)err.code, desc ? desc : "?");
                } else {
                    iris_plugin_log("iris_rk: finishWriting done path=%s size=%lld err=nil\n",
                        done_path, (long long)st.st_size);
                }
            } else {
                int se = errno;
                if (err) {
                    const char *dom = err.domain ? [err.domain UTF8String] : "?";
                    const char *desc = err.localizedDescription ? [err.localizedDescription UTF8String] : "?";
                    iris_plugin_log("iris_rk: finishWriting done path=%s stat_errno=%d err=%s:%ld (%s)\n",
                        done_path, se, dom ? dom : "?", (long)err.code, desc ? desc : "?");
                } else {
                    iris_plugin_log("iris_rk: finishWriting done path=%s stat_errno=%d err=nil\n",
                        done_path, se);
                }
            }
        } else if (err) {
            const char *dom = err.domain ? [err.domain UTF8String] : "?";
            const char *desc = err.localizedDescription ? [err.localizedDescription UTF8String] : "?";
            iris_plugin_log("iris_rk: finishWriting done path=(unknown) err=%s:%ld (%s)\n",
                dom ? dom : "?", (long)err.code, desc ? desc : "?");
        } else {
            iris_plugin_log("iris_rk: finishWriting done path=(unknown) err=nil\n");
        }
        FinishWritingHandler cb = pending;
        pending = nullptr;
        if (cb) {
            cb(err);
            Block_release(cb);
        }
    };
    ((void (*)(id, SEL, id))original_finish_writing)(self, _cmd, wrapped);
}

bool name_matches_any(const char *name, const char *const *keys, size_t nkeys)
{
    if (!name) return false;
    for (size_t i = 0; i < nkeys; i++) {
        if (strstr(name, keys[i]) != nullptr) return true;
    }
    return false;
}

void log_matching_methods(const char *label, Class cls, const char *const *keys, size_t nkeys)
{
    if (!cls) {
        iris_plugin_log("iris_rk: probe %s not found\n", label);
        return;
    }
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    int shown = 0;
    for (unsigned int i = 0; i < count && shown < 16; i++) {
        const char *name = sel_getName(method_getName(list[i]));
        if (name_matches_any(name, keys, nkeys)) {
            const char *enc = method_getTypeEncoding(list[i]);
            iris_plugin_log("iris_rk: method %s %s [%s]\n", label, name, enc ? enc : "?");
            shown++;
        }
    }
    if (list) free(list);
    if (shown == 0) {
        iris_plugin_log("iris_rk: probe %s (%u methods, 0 matched)\n", label, count);
    }
}

void install_finish_hook(Class cls)
{
    SEL sel = sel_registerName("finishWritingWithCompletionHandler:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        iris_plugin_log("iris_rk: RPMovieWriter finishWritingWithCompletionHandler: not found\n");
        return;
    }
    const char *enc = method_getTypeEncoding(m);
    unsigned int nargs = method_getNumberOfArguments(m);
    if (nargs != 3 || !enc || strstr(enc, "@?") == nullptr) {
        iris_plugin_log("iris_rk: RPMovieWriter finishWriting skip unexpected sig nargs=%u enc=%s\n",
            nargs, enc ? enc : "?");
        return;
    }
    original_finish_writing = method_getImplementation(m);
    method_setImplementation(m, (IMP)replaced_finish_writing);
    iris_plugin_log("iris_rk: RPMovieWriter finishWriting hook installed (enc=%s)\n", enc);
}

void probe_replaykit_photos(Class mw_cls)
{
    static const char *const mw_keys[] = {
        "finish", "save", "Save", "photo", "Photo", "camera", "Camera", "asset"
    };
    log_matching_methods("-[RPMovieWriter]", mw_cls, mw_keys, sizeof(mw_keys) / sizeof(mw_keys[0]));
    Class pu_cls = objc_getClass("RPPhotosUtility");
    static const char *const pu_keys[] = {
        "save", "Save", "video", "Video", "photo", "Photo", "asset", "Asset", "roll", "Roll"
    };
    log_matching_methods("+[RPPhotosUtility]", pu_cls ? object_getClass((id)pu_cls) : nullptr,
        pu_keys, sizeof(pu_keys) / sizeof(pu_keys[0]));
    log_matching_methods("-[RPPhotosUtility]", pu_cls, pu_keys, sizeof(pu_keys) / sizeof(pu_keys[0]));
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
        install_finish_hook(cls);
        probe_replaykit_photos(cls);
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
