/* 23G90 AVC encoder. VideoToolbox owns the session and frame tokens. */
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#include <ptrauth.h>
#ifdef ANNIBALE_OPENH264
#include <wels/codec_api.h>
#else
#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <mach/mach_time.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include "hakios_iris.h"
#endif

extern "C" {
CFTypeID VTVideoEncoderGetClassID(void);
OSStatus CMDerivedObjectCreate(CFAllocatorRef, const void *, CFTypeID, CFTypeRef *);
void *CMBaseObjectGetDerivedStorage(CFTypeRef);
OSStatus VTEncoderSessionSetPixelBufferAttributes(void *, CFDictionaryRef);
OSStatus VTEncoderSessionEmitEncodedFrame(void *, void *, OSStatus, VTEncodeInfoFlags, CMSampleBufferRef);
OSStatus VTRegisterVideoEncoderWithInfo(CMVideoCodecType, CFDictionaryRef,
    OSStatus (*)(CMVideoCodecType, CFAllocatorRef, CFTypeRef *));
extern const CFStringRef kVTVideoEncoder_EncoderNameKey, kVTVideoEncoder_Rating;
extern const CFStringRef kVTVideoEncoder_IsHardwareAccelerated, kVTVideoEncoder_AllowSandboxedEncode;
extern const CFStringRef kVTVideoEncoderInfo_SupportedProfileArray;
void iris_plugin_log(const char *format, ...);
}

namespace {

#ifdef ANNIBALE_OPENH264
#define ANNIBALE_AVC_PROFILE_LEVEL kVTProfileLevel_H264_Baseline_AutoLevel
#define ANNIBALE_AVC_PROFILE_IDC 66
#else
#define ANNIBALE_AVC_PROFILE_LEVEL kVTProfileLevel_H264_High_AutoLevel
#define ANNIBALE_AVC_PROFILE_IDC 100
#endif

struct Encoder {
    void *session;
#ifdef ANNIBALE_OPENH264
    ISVCEncoder *codec;
    uint8_t *uv;
#else
    int fd;
    uint32_t sid;
    uint8_t *output;
#endif
    CMVideoDimensions size;
    CMVideoFormatDescriptionRef format;
    int bitrate, fps, interval;
    bool is_airplay;
    bool bitrate_set;
    unsigned int prop_log_count;
#ifndef ANNIBALE_OPENH264
    uint64_t stat_window_ns;
    uint64_t stat_enc_ns;
    uint64_t stat_bytes;
    uint32_t stat_frames;
#endif
};

#ifndef ANNIBALE_OPENH264
uint64_t monotonic_ns(void)
{
    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (mach_absolute_time() * tb.numer) / (tb.denom ? tb.denom : 1);
}
#endif

Encoder *storage(CFTypeRef object)
{
    return static_cast<Encoder *>(CMBaseObjectGetDerivedStorage(object));
}

void stop(Encoder *e)
{
#ifdef ANNIBALE_OPENH264
    if (e->codec) {
        e->codec->Uninitialize();
        WelsDestroySVCEncoder(e->codec);
        e->codec = nullptr;
    }
    free(e->uv);
    e->uv = nullptr;
#else
    if (e->fd >= 0) {
        if (e->sid) ioctl(e->fd, IRIS_IOC_CLOSE_SESSION, &e->sid);
        close(e->fd);
        e->fd = -1;
        e->sid = 0;
    }
    free(e->output);
    e->output = nullptr;
#endif
    if (e->format) CFRelease(e->format);
    e->format = nullptr;
}

OSStatus invalidate(CFTypeRef object)
{
    Encoder *e = storage(object);
    stop(e);
    e->session = nullptr;
    return noErr;
}

void finalize(CFTypeRef object)
{
    stop(storage(object));
}

OSStatus start(CFTypeRef object, void *session, CMVideoDimensions size, CFDictionaryRef)
{
    if (size.width < 16 || size.height < 16 || size.width > 2880 || size.height > 2880 ||
        (size.width | size.height) & 1) {
        iris_plugin_log("iris_avc[%s]: start rejected dim %dx%d\n", getprogname(), (int)size.width, (int)size.height);
        return kVTParameterErr;
    }
#ifndef ANNIBALE_OPENH264
    if (size.width < IRIS_MIN_DIM || size.height < IRIS_MIN_DIM ||
        size.width * size.height > IRIS_AVC_MAX_PIXELS) {
        iris_plugin_log("iris_avc[%s]: start rejected iris limit %dx%d\n", getprogname(), (int)size.width, (int)size.height);
        return kVTParameterErr;
    }
#endif
    Encoder *e = storage(object);
    e->session = session;
    e->size = size;
    if (e->is_airplay && !e->bitrate_set) {
        int pixels = (int)size.width * (int)size.height;
        e->bitrate = pixels > (1920 * 1080) ? 12000000 : 8000000;
    }
    iris_plugin_log("iris_avc[%s]: start %dx%d bitrate=%d fps=%d\n",
        getprogname(), (int)size.width, (int)size.height, e->bitrate, e->fps);
    NSDictionary *attributes = @{
        (id)kCVPixelBufferWidthKey: @(size.width), (id)kCVPixelBufferHeightKey: @(size.height),
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
        (id)kCVPixelBufferBytesPerRowAlignmentKey: @(128),
        (id)kCVPixelBufferPlaneAlignmentKey: @(4096),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{}
    };
    return VTEncoderSessionSetPixelBufferAttributes(session, (CFDictionaryRef)attributes);
}

#ifdef ANNIBALE_OPENH264
OSStatus prepare(Encoder *e)
{
    SEncParamExt cfg = {};
    if (WelsCreateSVCEncoder(&e->codec) || !e->codec) return kVTVideoEncoderNotAvailableNowErr;
    int level = WELS_LOG_ERROR;
    e->codec->SetOption(ENCODER_OPTION_TRACE_LEVEL, &level);
    if (e->codec->GetDefaultParams(&cfg)) return kVTVideoEncoderMalfunctionErr;
    cfg.iUsageType = CAMERA_VIDEO_REAL_TIME;
    cfg.iComplexityMode = LOW_COMPLEXITY;
    cfg.iPicWidth = cfg.sSpatialLayers[0].iVideoWidth = e->size.width;
    cfg.iPicHeight = cfg.sSpatialLayers[0].iVideoHeight = e->size.height;
    cfg.iTargetBitrate = cfg.sSpatialLayers[0].iSpatialBitrate = e->bitrate;
    cfg.fMaxFrameRate = cfg.sSpatialLayers[0].fFrameRate = e->fps;
    cfg.iRCMode = RC_BITRATE_MODE;
    cfg.iTemporalLayerNum = cfg.iSpatialLayerNum = cfg.iMultipleThreadIdc = 1;
    cfg.sSpatialLayers[0].uiProfileIdc = PRO_BASELINE;
    // Keep avcC stable across IDRs within a fixed-resolution session.
    cfg.eSpsPpsIdStrategy = CONSTANT_ID;
    cfg.bEnableFrameSkip = false;
    cfg.uiIntraPeriod = e->interval;
    if (e->codec->InitializeExt(&cfg)) return kVTVideoEncoderMalfunctionErr;
    e->uv = static_cast<uint8_t *>(malloc(e->size.width * e->size.height / 2));
    return e->uv ? noErr : kVTAllocationFailedErr;
}

#else
OSStatus prepare(Encoder *e)
{
    e->fd = open("/dev/hakios-iris", O_RDWR | O_CLOEXEC);
    if (e->fd < 0) {
        iris_plugin_log("iris_avc[%s]: open /dev/hakios-iris failed errno=%d\n", getprogname(), errno);
        return kVTVideoEncoderNotAvailableNowErr;
    }
    iris_encoder_params params = {{IRIS_CODEC_H264, (uint32_t)e->size.width, (uint32_t)e->size.height, 0},
        (uint32_t)e->bitrate, (uint32_t)e->fps, (uint32_t)e->interval};
    if (ioctl(e->fd, IRIS_IOC_OPEN_ENCODER, &params) || !params.session.session_id) {
        iris_plugin_log("iris_avc[%s]: OPEN_ENCODER %dx%d failed errno=%d sid=%u\n",
            getprogname(), (int)e->size.width, (int)e->size.height, errno, params.session.session_id);
        return kVTVideoEncoderNotAvailableNowErr;
    }
    e->sid = params.session.session_id;
    iris_plugin_log("iris_avc[%s]: OPEN_ENCODER ok sid=%u %dx%d bitrate=%d fps=%d\n",
        getprogname(), e->sid, (int)e->size.width, (int)e->size.height, e->bitrate, e->fps);
    e->output = static_cast<uint8_t *>(malloc(IRIS_MAX_BITSTREAM_BYTES));
    return e->output ? noErr : kVTAllocationFailedErr;
}
#endif

// Put SPS/PPS in avcC and length-prefix the remaining Annex B NALs.
OSStatus sample(Encoder *e, const uint8_t *data, size_t bytes, CMTime pts, CMTime duration, CMSampleBufferRef *out)
{
    const uint8_t *sets[2] = {};
    size_t lengths[2] = {};
    NSMutableData *payload = [NSMutableData data];
    bool idr = false, picture = false;
    size_t pos = 0;
    while (pos < bytes) {
        size_t zeros = pos;
        while (pos < bytes && data[pos] == 0) ++pos;
        if (pos - zeros < 2 || pos == bytes || data[pos++] != 1) return kVTVideoEncoderMalfunctionErr;
        size_t begin = pos;
        while (pos + 2 < bytes && (data[pos] || data[pos + 1] || data[pos + 2] != 1)) ++pos;
        if (pos + 2 >= bytes) pos = bytes;
        size_t end = pos;
        while (end > begin && !data[end - 1]) --end;
        if (end == begin) return kVTVideoEncoderMalfunctionErr;
        int type = data[begin] & 31;
        if (type == 7 || type == 8) {
            sets[type - 7] = data + begin;
            lengths[type - 7] = end - begin;
        } else {
            picture |= type == 1 || type == 5;
            idr |= type == 5;
            uint32_t length = htonl((uint32_t)(end - begin));
            [payload appendBytes:&length length:4];
            [payload appendBytes:data + begin length:end - begin];
        }
    }
    if (!picture || !!sets[0] != !!sets[1]) return kVTVideoEncoderMalfunctionErr;
    if (sets[0] && sets[1]) {
        CMVideoFormatDescriptionRef format = nullptr;
        OSStatus err = CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, lengths, 4, &format);
        if (err) return err;
        if (e->format) CFRelease(e->format);
        e->format = format;
    }
    size_t size = payload.length;
    if (!e->format || !size) return kVTVideoEncoderMalfunctionErr;
    CMBlockBufferRef block = nullptr;
    OSStatus err = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, 0, &block);
    if (err) return err;
    err = CMBlockBufferReplaceDataBytes(payload.bytes, block, 0, size);
    CMSampleTimingInfo timing = {duration, pts, pts};
    if (!err) err = CMSampleBufferCreateReady(NULL, block, e->format, 1, 1, &timing, 1, &size, out);
    CFRelease(block);
    if (!err && !idr) {
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(*out, true);
        if (!attachments || !CFArrayGetCount(attachments)) return kVTAllocationFailedErr;
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
                             kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
    }
    return err;
}

OSStatus encode(CFTypeRef object, void *token, CVPixelBufferRef image, CMTime pts, CMTime duration,
                CFDictionaryRef properties)
{
    @autoreleasepool {
        Encoder *e = storage(object);
        int w = e->size.width, h = e->size.height;
        if (!e->session || !image || CVPixelBufferGetPixelFormatType(image) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            CVPixelBufferGetWidth(image) != (size_t)w || CVPixelBufferGetHeight(image) != (size_t)h ||
            CVPixelBufferGetPlaneCount(image) != 2) return kVTParameterErr;
        bool force = properties && CFDictionaryGetValue(properties, kVTEncodeFrameOptionKey_ForceKeyFrame) == kCFBooleanTrue;
#ifdef ANNIBALE_OPENH264
        bool ready = e->codec;
#else
        bool ready = e->sid;
#endif
        if (!ready) {
            OSStatus err = prepare(e);
            if (err) { stop(e); return err; }
        }
        OSStatus err = CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        if (err) return err;
        CMSampleBufferRef buffer = nullptr;
#ifdef ANNIBALE_OPENH264
        SSourcePicture src = {};
        src.iColorFormat = videoFormatI420;
        src.iPicWidth = w;
        src.iPicHeight = h;
        src.iStride[0] = (int)CVPixelBufferGetBytesPerRowOfPlane(image, 0);
        src.iStride[1] = src.iStride[2] = w / 2;
        src.pData[0] = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(image, 0);
        src.pData[1] = e->uv;
        src.pData[2] = e->uv + w * h / 4;
        const auto *uv = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(image, 1);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(image, 1);
        if (!src.pData[0] || !uv || stride < (size_t)w || src.iStride[0] < w ||
            CVPixelBufferGetHeightOfPlane(image, 1) < (size_t)h / 2) {
            CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
            return kVTParameterErr;
        }
        for (int y = 0; y < h / 2; ++y)
            for (int x = 0; x < w / 2; ++x) {
                src.pData[1][y * (w / 2) + x] = uv[y * stride + 2 * x];
                src.pData[2][y * (w / 2) + x] = uv[y * stride + 2 * x + 1];
            }
        src.uiTimeStamp = CMTimeConvertScale(pts, 1000, kCMTimeRoundingMethod_Default).value;
        SFrameBSInfo bs = {};
        int result = (force && e->codec->ForceIntraFrame(true)) || e->codec->EncodeFrame(&src, &bs);
        CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        if (result || bs.iLayerNum < 1 || bs.iLayerNum > MAX_LAYER_NUM_OF_FRAME || bs.iFrameSizeInBytes <= 0)
            err = kVTVideoEncoderMalfunctionErr;
        else {
            NSMutableData *annex = [NSMutableData dataWithCapacity:bs.iFrameSizeInBytes];
            for (int i = 0; i < bs.iLayerNum; ++i) {
                const auto &layer = bs.sLayerInfo[i];
                const uint8_t *p = layer.pBsBuf;
                for (int j = 0; j < layer.iNalCount; ++j) {
                    int n = layer.pNalLengthInByte[j];
                    if (n < 5 || (size_t)n > (size_t)bs.iFrameSizeInBytes - annex.length) return kVTVideoEncoderMalfunctionErr;
                    [annex appendBytes:p length:n];
                    p += n;
                }
            }
            err = annex.length == (size_t)bs.iFrameSizeInBytes ?
                sample(e, (const uint8_t *)annex.bytes, annex.length, pts, duration, &buffer) : kVTVideoEncoderMalfunctionErr;
        }
#else
        iris_encode_frame frame = {e->sid, force ? IRIS_ENCODE_FORCE_IDR : 0u,
            (uintptr_t)CVPixelBufferGetBaseAddressOfPlane(image, 0),
            (uintptr_t)CVPixelBufferGetBaseAddressOfPlane(image, 1),
            (uint32_t)CVPixelBufferGetBytesPerRowOfPlane(image, 0),
            (uint32_t)CVPixelBufferGetBytesPerRowOfPlane(image, 1), (uintptr_t)e->output, IRIS_MAX_BITSTREAM_BYTES, 0};
        uint64_t t0 = e->is_airplay ? monotonic_ns() : 0;
        int result = ioctl(e->fd, IRIS_IOC_ENCODE_FRAME, &frame);
        int enc_errno = errno;
        uint64_t t1 = e->is_airplay ? monotonic_ns() : 0;
        CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        err = result || frame.bytes > IRIS_MAX_BITSTREAM_BYTES ? kVTVideoEncoderMalfunctionErr :
            sample(e, e->output, frame.bytes, pts, duration, &buffer);
        static bool logged_first_ok;
        static unsigned int enc_err_count;
        if (err != noErr) {
            enc_err_count++;
            if (enc_err_count <= 5 || (enc_err_count % 60) == 0) {
                iris_plugin_log("iris_avc[%s]: ENCODE err=%d result=%d errno=%d bytes=%u (n=%u)\n",
                    getprogname(), (int)err, result, enc_errno, frame.bytes, enc_err_count);
            }
        } else {
            if (!logged_first_ok) {
                logged_first_ok = true;
                iris_plugin_log("iris_avc[%s]: first encoded frame ok sid=%u bytes=%u\n",
                    getprogname(), e->sid, frame.bytes);
            }
            if (e->is_airplay) {
                if (e->stat_frames == 0) e->stat_window_ns = t0;
                e->stat_frames++;
                e->stat_bytes += frame.bytes;
                e->stat_enc_ns += (t1 > t0) ? (t1 - t0) : 0;
                if (e->stat_frames >= 60u) {
                    double secs = (t1 > e->stat_window_ns) ? (double)(t1 - e->stat_window_ns) / 1e9 : 1.0;
                    double fps = (double)e->stat_frames / (secs > 0.001 ? secs : 0.001);
                    double kbps = ((double)e->stat_bytes * 8.0) / ((secs > 0.001 ? secs : 0.001) * 1000.0);
                    double avg_ms = (double)e->stat_enc_ns / ((double)e->stat_frames * 1e6);
                    iris_plugin_log("iris_avc[airplayd]: stats %uf fps=%.1f kbps=%.0f avg=%uB enc=%.2fms target=%d\n",
                        e->stat_frames, fps, kbps, (unsigned)(e->stat_bytes / e->stat_frames), avg_ms, e->bitrate);
                    e->stat_frames = 0;
                    e->stat_bytes = 0;
                    e->stat_enc_ns = 0;
                    e->stat_window_ns = t1;
                }
            }
        }
#endif
        OSStatus sent = VTEncoderSessionEmitEncodedFrame(e->session, token, err, 0, err ? nullptr : buffer);
        if (buffer) CFRelease(buffer);
        return sent;
    }
}

OSStatus complete(CFTypeRef, CMTime) { return noErr; } // No frames are held across calls.

OSStatus supported(CFTypeRef, CFDictionaryRef *out)
{
    NSDictionary *number = @{(id)kVTPropertyTypeKey:(id)kVTPropertyType_Number,
        (id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadWrite};
    NSDictionary *boolean = @{(id)kVTPropertyTypeKey:(id)kVTPropertyType_Boolean,
        (id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadWrite};
    NSDictionary *acceleration = @{(id)kVTPropertyTypeKey:(id)kVTPropertyType_Boolean,
        (id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadOnly};
    NSDictionary *profile = @{(id)kVTPropertyTypeKey:(id)kVTPropertyType_Enumeration,
        (id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadWrite,
        (id)kVTPropertySupportedValueListKey:@[(id)ANNIBALE_AVC_PROFILE_LEVEL]};
    NSDictionary *readwrite = @{(id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadWrite};
    *out = (CFDictionaryRef)[@{(id)kVTCompressionPropertyKey_AverageBitRate:number,
        (id)kVTCompressionPropertyKey_DataRateLimits:readwrite,
        (id)kVTCompressionPropertyKey_RealTime:boolean,
        (id)kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder:acceleration,
        (id)kVTCompressionPropertyKey_ExpectedFrameRate:number,
        (id)kVTCompressionPropertyKey_AllowFrameReordering:boolean,
        (id)kVTCompressionPropertyKey_MaxKeyFrameInterval:number,
        (id)kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration:number,
        (id)kVTCompressionPropertyKey_ProfileLevel:profile} copy];
    return noErr;
}

OSStatus get(CFTypeRef object, CFStringRef key, CFAllocatorRef, CFTypeRef *out)
{
    Encoder *e = storage(object);
    if (CFEqual(key, kVTCompressionPropertyKey_AllowFrameReordering)) *out = CFRetain(kCFBooleanFalse);
    else if (CFEqual(key, kVTCompressionPropertyKey_RealTime)) *out = CFRetain(kCFBooleanTrue);
#ifdef ANNIBALE_OPENH264
    else if (CFEqual(key, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder)) *out = CFRetain(kCFBooleanFalse);
#else
    else if (CFEqual(key, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder)) *out = CFRetain(kCFBooleanTrue);
#endif
    else if (CFEqual(key, kVTCompressionPropertyKey_AverageBitRate)) *out = CFRetain(@(e->bitrate));
    else if (CFEqual(key, kVTCompressionPropertyKey_ExpectedFrameRate)) *out = CFRetain(@(e->fps));
    else if (CFEqual(key, kVTCompressionPropertyKey_MaxKeyFrameInterval)) *out = CFRetain(@(e->interval));
    else if (CFEqual(key, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration)) *out = CFRetain(@((double)e->interval / (e->fps > 0 ? e->fps : 30)));
    else if (CFEqual(key, kVTCompressionPropertyKey_ProfileLevel)) *out = CFRetain(ANNIBALE_AVC_PROFILE_LEVEL);
    else return kVTPropertyNotSupportedErr;
    return noErr;
}

OSStatus set(CFTypeRef object, CFStringRef key, CFTypeRef value)
{
    Encoder *e = storage(object);
    if (CFEqual(key, kVTCompressionPropertyKey_AllowFrameReordering))
        return value == kCFBooleanFalse ? noErr : kVTPropertyNotSupportedErr;
    if (CFEqual(key, kVTCompressionPropertyKey_RealTime))
        return value && CFGetTypeID(value) == CFBooleanGetTypeID() ? noErr : kVTParameterErr;
    if (CFEqual(key, kVTCompressionPropertyKey_ProfileLevel))
        return value && CFEqual(value, ANNIBALE_AVC_PROFILE_LEVEL) ? noErr : kVTParameterErr;
    if (CFEqual(key, kVTCompressionPropertyKey_DataRateLimits)) {
        if (!value || CFGetTypeID(value) != CFArrayGetTypeID()) return kVTParameterErr;
        NSArray *arr = (NSArray *)value;
        if (arr.count < 2 || ![arr[0] isKindOfClass:[NSNumber class]] || ![arr[1] isKindOfClass:[NSNumber class]])
            return kVTParameterErr;
        double bytes = [arr[0] doubleValue];
        double secs = [arr[1] doubleValue];
        if (bytes <= 0.0 || secs <= 0.0) return kVTParameterErr;
        long long bps = (long long)(bytes * 8.0 / secs + 0.5);
        if (e->is_airplay) {
            int pixels = (int)e->size.width * (int)e->size.height;
            long long floor_bps = pixels > (1920 * 1080) ? 4000000LL : 2500000LL;
            if (bps < floor_bps) bps = floor_bps;
        }
#ifndef ANNIBALE_OPENH264
        if (bps < IRIS_AVC_MIN_BITRATE) bps = IRIS_AVC_MIN_BITRATE;
#else
        if (bps < 64000LL) bps = 64000LL;
#endif
        if (bps > 25000000LL) bps = 25000000LL;
        int prev = e->bitrate;
        e->bitrate = (int)bps;
        e->bitrate_set = true;
        if (e->is_airplay && e->prop_log_count < 16) {
            e->prop_log_count++;
            iris_plugin_log("iris_avc[airplayd]: set DataRateLimits %.0fB/%.2fs -> bitrate=%d (prev=%d sid=%u)\n",
                bytes, secs, e->bitrate, prev,
#ifdef ANNIBALE_OPENH264
                0u
#else
                e->sid
#endif
            );
        }
#ifndef ANNIBALE_OPENH264
        if (e->sid && (e->bitrate >= prev * 2 || e->bitrate * 2 <= prev)) stop(e);
#endif
        return noErr;
    }
    if (!value || CFGetTypeID(value) != CFNumberGetTypeID()) return kVTPropertyNotSupportedErr;
    if (CFEqual(key, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration)) {
        double secs = [(NSNumber *)value doubleValue];
        if (secs <= 0.0) return kVTParameterErr;
        int frames = (int)(secs * (e->fps > 0 ? e->fps : 60) + 0.5);
        if (frames < 1) frames = 1;
#ifndef ANNIBALE_OPENH264
        if (frames > IRIS_AVC_MAX_INTERVAL) frames = IRIS_AVC_MAX_INTERVAL;
#else
        if (frames > 10000) frames = 10000;
#endif
        e->interval = frames;
        return noErr;
    }
    int n = [(NSNumber *)value intValue];
    if (n <= 0) return kVTParameterErr;
#ifndef ANNIBALE_OPENH264
    if ((CFEqual(key, kVTCompressionPropertyKey_AverageBitRate) && n < IRIS_AVC_MIN_BITRATE) ||
        (CFEqual(key, kVTCompressionPropertyKey_MaxKeyFrameInterval) && n > IRIS_AVC_MAX_INTERVAL))
        return kVTParameterErr;
#endif
    int *target = nullptr;
    bool is_bitrate = false;
    if (CFEqual(key, kVTCompressionPropertyKey_AverageBitRate) && n <= 50000000) {
        target = &e->bitrate;
        is_bitrate = true;
        if (e->is_airplay) {
            int pixels = (int)e->size.width * (int)e->size.height;
            int floor_bps = pixels > (1920 * 1080) ? 4000000 : 2500000;
            if (n < floor_bps) n = floor_bps;
            if (n > 25000000) n = 25000000;
        }
        e->bitrate_set = true;
    } else if (CFEqual(key, kVTCompressionPropertyKey_ExpectedFrameRate) && n <= 60) {
        target = &e->fps;
    } else if (CFEqual(key, kVTCompressionPropertyKey_MaxKeyFrameInterval) && n <= 10000) {
        target = &e->interval;
    } else {
        return kVTPropertyNotSupportedErr;
    }
    int prev = *target;
    if (prev == n) return noErr;
    *target = n;
    if (e->is_airplay && e->prop_log_count < 16) {
        e->prop_log_count++;
        const char *kname = is_bitrate ? "AverageBitRate" :
            (target == &e->fps ? "ExpectedFrameRate" : "MaxKeyFrameInterval");
        iris_plugin_log("iris_avc[airplayd]: set %s %d -> %d (sid=%u)\n", kname, prev, n,
#ifdef ANNIBALE_OPENH264
            0u
#else
            e->sid
#endif
        );
    }
#ifdef ANNIBALE_OPENH264
    stop(e);
#else
    /* Do not tear down & reopen the VPU35 hardware session on live fps/interval tweaks
     * or small bitrate jitter — reopening stalls mirroring and drops frames. */
    if (!e->sid) return noErr;
    if (is_bitrate && (n >= prev * 2 || n * 2 <= prev)) stop(e);
#endif
    return noErr;
}

// CMBaseObject and VTVideoEncoder v3 layout used by 23G90 VCPHEVC.
struct Base {
    size_t version, bytes;
    void *initialize;
    decltype(invalidate) *__ptrauth(ptrauth_key_asia, 1, 0x3af8) close;
    decltype(finalize) *__ptrauth(ptrauth_key_asia, 1, 0x5680) destroy;
    void *description;
    decltype(get) *__ptrauth(ptrauth_key_asia, 1, 0x9725) copy;
    decltype(set) *__ptrauth(ptrauth_key_asia, 1, 0x2724) property;
    void *equal, *hash;
};
struct ClassMethods {
    size_t version;
    decltype(start) *__ptrauth(ptrauth_key_asia, 1, 0x6411) begin;
    decltype(encode) *__ptrauth(ptrauth_key_asia, 1, 0x89f7) frame;
    decltype(complete) *__ptrauth(ptrauth_key_asia, 1, 0x434e) drain;
    decltype(supported) *__ptrauth(ptrauth_key_asia, 1, 0x78fe) props;
    void *optional[17];
};
struct Table {
    uintptr_t reserved;
    const Base *__ptrauth(ptrauth_key_asda, 1, 0xb911) base;
    const ClassMethods *__ptrauth(ptrauth_key_asda, 1, 0x076b) derived;
};
const Base base = {1, sizeof(Encoder), nullptr, invalidate, finalize, nullptr, get, set, nullptr, nullptr};
const ClassMethods methods = {3, start, encode, complete, supported, {}};
const Table table = {0, &base, &methods};

OSStatus create(CMVideoCodecType type, CFAllocatorRef allocator, CFTypeRef *out)
{
    if (type != kCMVideoCodecType_H264) return kVTCouldNotFindVideoEncoderErr;
    OSStatus err = CMDerivedObjectCreate(allocator, &table, VTVideoEncoderGetClassID(), out);
    if (!err) {
        Encoder *e = storage(*out);
#ifndef ANNIBALE_OPENH264
        e->fd = -1;
#endif
        const char *prog = getprogname();
        e->is_airplay = prog && strcmp(prog, "airplayd") == 0;
        e->bitrate_set = false;
        e->prop_log_count = 0;
        e->bitrate = e->is_airplay ? 12000000 : 4000000;
        e->interval = 60;
        e->fps = e->is_airplay ? 60 : 30;
    }
    return err;
}
#ifndef ANNIBALE_OPENH264
typedef struct _DNSServiceRef_t *HakiosDNSServiceRef;
typedef uint32_t HakiosDNSServiceFlags;
typedef int32_t HakiosDNSServiceErrorType;
typedef void (*HakiosDNSServiceBrowseReply)(
    HakiosDNSServiceRef sdRef,
    HakiosDNSServiceFlags flags,
    uint32_t interfaceIndex,
    HakiosDNSServiceErrorType errorCode,
    const char *serviceName,
    const char *regtype,
    const char *replyDomain,
    void *context);
typedef HakiosDNSServiceErrorType (*HakiosDNSServiceBrowseFn)(
    HakiosDNSServiceRef *sdRef,
    HakiosDNSServiceFlags flags,
    uint32_t interfaceIndex,
    const char *regtype,
    const char *domain,
    HakiosDNSServiceBrowseReply callBack,
    void *context);
typedef int (*HakiosDNSServiceRefSockFDFn)(HakiosDNSServiceRef sdRef);
typedef HakiosDNSServiceErrorType (*HakiosDNSServiceProcessResultFn)(HakiosDNSServiceRef sdRef);
typedef void (*HakiosDNSServiceRefDeallocateFn)(HakiosDNSServiceRef sdRef);

static int g_mdns_browse_hits;

void airplay_mdns_browse_cb(
    HakiosDNSServiceRef,
    HakiosDNSServiceFlags flags,
    uint32_t interface_index,
    HakiosDNSServiceErrorType error_code,
    const char *service_name,
    const char *regtype,
    const char *reply_domain,
    void *)
{
    char ifname[IF_NAMESIZE] = "?";
    if (interface_index != 0) {
        if_indextoname(interface_index, ifname);
    }
    const char *op = (flags & 0x2u) ? "ADD" : "RMV";
    g_mdns_browse_hits++;
    iris_plugin_log("iris_avc[airplayd]: mDNS _airplay._tcp %s name='%s' type='%s' domain='%s' if=%s(%u) err=%d\n",
        op, service_name ? service_name : "", regtype ? regtype : "",
        reply_domain ? reply_domain : "", ifname, interface_index, (int)error_code);
}

bool en0_ipv4_addr(char *buf, size_t cap, uint32_t *ifidx_out)
{
    struct ifaddrs *ifas = nullptr;
    if (getifaddrs(&ifas) != 0 || !ifas) return false;
    bool found = false;
    for (struct ifaddrs *ifa = ifas; ifa != nullptr; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || strcmp(ifa->ifa_name, "en0") != 0) continue;
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
        const struct sockaddr_in *sin = (const struct sockaddr_in *)ifa->ifa_addr;
        uint32_t ip = ntohl(sin->sin_addr.s_addr);
        if (ip == 0 || (ip >> 24) == 127 || (ip >> 16) == 0xa9fe) continue;
        if (buf && cap > 0) {
            inet_ntop(AF_INET, &sin->sin_addr, buf, (socklen_t)cap);
        }
        if (ifidx_out) {
            *ifidx_out = if_nametoindex("en0");
        }
        found = true;
        break;
    }
    freeifaddrs(ifas);
    return found;
}

void *airplay_mdns_probe_thread(void *)
{
    auto fn_browse = (HakiosDNSServiceBrowseFn)dlsym(RTLD_DEFAULT, "DNSServiceBrowse");
    auto fn_sock = (HakiosDNSServiceRefSockFDFn)dlsym(RTLD_DEFAULT, "DNSServiceRefSockFD");
    auto fn_proc = (HakiosDNSServiceProcessResultFn)dlsym(RTLD_DEFAULT, "DNSServiceProcessResult");
    auto fn_dealloc = (HakiosDNSServiceRefDeallocateFn)dlsym(RTLD_DEFAULT, "DNSServiceRefDeallocate");
    if (!fn_browse || !fn_sock || !fn_proc || !fn_dealloc) {
        iris_plugin_log("iris_avc[airplayd]: mDNS probe missing symbols\n");
        return nullptr;
    }

    HakiosDNSServiceRef sdref = nullptr;
    HakiosDNSServiceErrorType err = -1;
    for (int attempt = 1; attempt <= 3; attempt++) {
        err = fn_browse(&sdref, 0, 0, "_airplay._tcp", nullptr, airplay_mdns_browse_cb, nullptr);
        if (err == 0 && sdref != nullptr) break;
        iris_plugin_log("iris_avc[airplayd]: mDNS browse _airplay._tcp attempt=%d err=%d\n", attempt, (int)err);
        if (sdref) {
            fn_dealloc(sdref);
            sdref = nullptr;
        }
        sleep(5);
    }
    if (err != 0 || sdref == nullptr) {
        iris_plugin_log("iris_avc[airplayd]: mDNS browse _airplay._tcp failed err=%d\n", (int)err);
        return nullptr;
    }
    int fd = fn_sock(sdref);
    iris_plugin_log("iris_avc[airplayd]: mDNS browse _airplay._tcp err=0 fd=%d\n", fd);
    if (fd < 0) {
        fn_dealloc(sdref);
        return nullptr;
    }

    HakiosDNSServiceRef en0_ref = nullptr;
    int en0_fd = -1;
    bool logged_30s = false;
    bool en0_seen = false;
    int ticks_since_en0 = 0;
    bool logged_en0_30s = false;
    for (int i = 0; i < 120; i++) {
        if (!en0_seen) {
            char ipbuf[INET_ADDRSTRLEN] = "";
            uint32_t ifidx = 0;
            if (en0_ipv4_addr(ipbuf, sizeof(ipbuf), &ifidx) && ifidx != 0) {
                en0_seen = true;
                HakiosDNSServiceErrorType e2 = fn_browse(&en0_ref, 0, ifidx, "_airplay._tcp", nullptr,
                    airplay_mdns_browse_cb, nullptr);
                en0_fd = (e2 == 0 && en0_ref != nullptr) ? fn_sock(en0_ref) : -1;
                iris_plugin_log("iris_avc[airplayd]: en0 ipv4 up (%s ifidx=%u), fresh browse err=%d fd=%d\n",
                    ipbuf, ifidx, (int)e2, en0_fd);
            }
        } else {
            ticks_since_en0++;
        }

        struct pollfd pfds[2] = {{fd, POLLIN, 0}, {en0_fd, POLLIN, 0}};
        nfds_t nfds = (en0_fd >= 0) ? 2 : 1;
        int pr = poll(pfds, nfds, 5000);
        if (pr > 0) {
            if (pfds[0].revents & POLLIN) {
                HakiosDNSServiceErrorType perr = fn_proc(sdref);
                if (perr != 0) {
                    iris_plugin_log("iris_avc[airplayd]: mDNS ProcessResult err=%d\n", (int)perr);
                    break;
                }
            }
            if (nfds == 2 && (pfds[1].revents & POLLIN)) {
                HakiosDNSServiceErrorType perr2 = fn_proc(en0_ref);
                if (perr2 != 0) {
                    iris_plugin_log("iris_avc[airplayd]: mDNS en0 ProcessResult err=%d\n", (int)perr2);
                    fn_dealloc(en0_ref);
                    en0_ref = nullptr;
                    en0_fd = -1;
                }
            }
        } else if (pr < 0 && errno != EINTR) {
            iris_plugin_log("iris_avc[airplayd]: mDNS poll errno=%d\n", errno);
            break;
        }
        if (!logged_30s && i >= 5) {
            logged_30s = true;
            if (g_mdns_browse_hits == 0) {
                iris_plugin_log("iris_avc[airplayd]: mDNS _airplay._tcp still 0 services after 30s (en0_up=%d)\n",
                    en0_seen ? 1 : 0);
            }
        }
        if (en0_seen && !logged_en0_30s && ticks_since_en0 >= 6) {
            logged_en0_30s = true;
            if (g_mdns_browse_hits == 0) {
                iris_plugin_log("iris_avc[airplayd]: mDNS _airplay._tcp still 0 services 30s after en0 ipv4 up\n");
            }
        }
    }
    if (en0_ref) fn_dealloc(en0_ref);
    fn_dealloc(sdref);
    return nullptr;
}
#endif

}

extern "C" OSStatus annibale_register_avc(bool mirroring)
{
    @autoreleasepool {
#ifdef ANNIBALE_OPENH264
        NSDictionary *info = @{@"CMClassImplementationID":@"org.hackios.avc.openh264",
            (id)kVTVideoEncoder_EncoderNameKey:@"OpenH264", (id)kVTVideoEncoder_Rating:@90,
            (id)kVTVideoEncoder_IsHardwareAccelerated:@NO, (id)kVTVideoEncoder_AllowSandboxedEncode:@YES,
            (id)kVTVideoEncoderInfo_SupportedProfileArray:@[@(ANNIBALE_AVC_PROFILE_IDC)]};
#else
        NSDictionary *info = @{@"CMClassImplementationID":@"org.hackios.avc.iris",
            (id)kVTVideoEncoder_EncoderNameKey:@"Qualcomm Iris AVC", (id)kVTVideoEncoder_Rating:@90,
            (id)kVTVideoEncoder_IsHardwareAccelerated:@YES, (id)kVTVideoEncoder_AllowSandboxedEncode:@YES,
            (id)kVTVideoEncoderInfo_SupportedProfileArray:@[@(ANNIBALE_AVC_PROFILE_IDC)]};
#endif
        OSStatus status = VTRegisterVideoEncoderWithInfo(kCMVideoCodecType_H264, (CFDictionaryRef)info, create);
        if (!status && mirroring) {
            // The 23G90 ftvc passthrough selects the legacy H.264 encoder for AirPlay.
            // Select AVC and 420v end-to-end (eliminates airplayd's 420f -> 420v CPU CSC pass)
            // only in this process, without changing the persistent domain.
            NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.coremedia"];
            [defaults registerDefaults:@{
                @"wirelessdisplay_encoder_codec_type": @"avc1",
                @"wirelessdisplay_writeback_pixel_format": @"420v",
                @"wirelessdisplay_encoder_input_pixel_format": @"420v",
            }];
            [defaults release];
            // AVConference sends through avconferenced, outside this encoder's process.
            // Use AirPlaySender's TCP screen stream so VideoToolbox sees the AVC encoder.
            NSUserDefaults *airplay = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.airplay"];
            [airplay registerDefaults:@{@"AVConferenceBasedScreenMirroring":@NO}];
            [airplay release];
            iris_plugin_log("iris_avc[airplayd]: registered AVC + defaults (codec=avc1, writeback=420v, input=420v, AVConference=NO)\n");
#ifndef ANNIBALE_OPENH264
            static bool mdns_started;
            if (!mdns_started) {
                mdns_started = true;
                pthread_t tid;
                if (pthread_create(&tid, nullptr, airplay_mdns_probe_thread, nullptr) == 0) {
                    pthread_detach(tid);
                }
            }
#endif
        }
        return status;
    }
}
