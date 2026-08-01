//
//  PS3EyeDALStream.mm
//  PS3Eye DAL plugin
//
//  The stream owns the PS3 Eye camera: on startStream it opens the camera via
//  the ps3eye library (libusb), spawns a capture thread that pulls RAW8 Bayer
//  frames and debayers them to RGB, converts to UYVY, wraps each frame in a
//  CMSampleBuffer and enqueues it into the client's CMSimpleQueue.
//
#import "PS3EyeDALStream.h"

#import <mach/mach_time.h>
#import <CoreMediaIO/CMIOSampleBuffer.h>
#import <CoreVideo/CVPixelBuffer.h>
#import <CoreMedia/CMFormatDescription.h>

#import "PS3EyeDALLogging.h"
#import "PS3EyeDALObjectStore.h"

#include <thread>
#include <atomic>
#include <vector>

#include "ps3eye.h"

// The DAL reports formats via CMFormatDescription. We advertise one format:
// UYVY 640x480 @ 60fps (the camera's native VGA mode).
#define PSEYE_WIDTH  640
#define PSEYE_HEIGHT 480
#define PSEYE_FPS    60

// Default capture settings; can be overridden with:
//   defaults write io.github.kentwait.pseye.dal-plugin Width 320
//   defaults write io.github.kentwait.pseye.dal-plugin Height 240
//   defaults write io.github.kentwait.pseye.dal-plugin FPS 125
#define DEFAULTS_KEY_WIDTH  @"Width"
#define DEFAULTS_KEY_HEIGHT @"Height"
#define DEFAULTS_KEY_FPS    @"FPS"

@interface PS3EyeDALStream () {
    CMSimpleQueueRef _queue;
    CFTypeRef _clock;
    std::shared_ptr<ps3eye::PS3EYECam> _camera;
    std::thread _captureThread;
    std::atomic<bool> _stopRequested;
    std::atomic<bool> _streaming;
    CMIODeviceStreamQueueAlteredProc _alteredProc;
    void *_alteredRefCon;
    UInt64 _sequenceNumber;
    // current mode
    uint32_t _width;
    uint32_t _height;
    uint16_t _fps;
}

@end

@implementation PS3EyeDALStream

// C++ trampoline: std::thread lambdas cannot capture ObjC `self`/'this'.
static void captureThreadTrampoline(void *ctx) {
    PS3EyeDALStream *stream = (__bridge PS3EyeDALStream *)ctx;
    [stream captureLoop];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _width = PSEYE_WIDTH;
        _height = PSEYE_HEIGHT;
        _fps = PSEYE_FPS;
        _sequenceNumber = 0;
        _stopRequested = false;
        _streaming = false;

        // Allow override via `defaults write` (handy for 320x240 @ 125fps).
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSInteger w = [defaults integerForKey:DEFAULTS_KEY_WIDTH];
        NSInteger h = [defaults integerForKey:DEFAULTS_KEY_HEIGHT];
        NSInteger f = [defaults integerForKey:DEFAULTS_KEY_FPS];
        if (w == 320 && h == 240) {
            _width = 320;
            _height = 240;
        }
        if (f > 0 && f <= 187) {
            _fps = (uint16_t)f;
        }
        DLog(@"stream init mode %ux%u @ %u fps", _width, _height, _fps);
    }
    return self;
}

- (void)dealloc {
    [self stopStream];
    if (_clock) {
        CMIOStreamClockInvalidate(_clock);
        CFRelease(_clock);
        _clock = NULL;
    }
    if (_queue) {
        CFRelease(_queue);
        _queue = NULL;
    }
}

#pragma mark - Queue & clock

- (CMSimpleQueueRef)queue {
    if (_queue == NULL) {
        // One second of frames is a reasonable queue depth.
        OSStatus err = CMSimpleQueueCreate(kCFAllocatorDefault, _fps + 8, &_queue);
        if (err != noErr) {
            ELog(@"CMSimpleQueueCreate err %d", err);
        }
    }
    return _queue;
}

- (CFTypeRef)clock {
    if (_clock == NULL) {
        OSStatus err = CMIOStreamClockCreate(kCFAllocatorDefault,
                                             CFSTR("PS3EyeDAL::clock"),
                                             (__bridge void *)self,
                                             CMTimeMake(1, 10),
                                             100, 10, &_clock);
        if (err != noErr) {
            ELog(@"CMIOStreamClockCreate err %d", err);
        }
    }
    return _clock;
}

- (CMSimpleQueueRef)copyBufferQueueWithAlteredProc:(CMIODeviceStreamQueueAlteredProc)alteredProc alteredRefCon:(void *)alteredRefCon {
    _alteredProc = alteredProc;
    _alteredRefCon = alteredRefCon;
    CFRetain(self.queue);
    return self.queue;
}

#pragma mark - Stream lifecycle

- (OSStatus)startStream {
    if (_streaming) {
        return kCMIOHardwareNoError;
    }

    // Find the camera
    auto &devs = ps3eye::PS3EYECam::getDevices(true);
    if (devs.empty()) {
        ELog(@"No PS3 Eye camera found");
        return kCMIOHardwareNotRunningError;
    }
    _camera = devs[0];

    if (!_camera->init(_width, _height, _fps, ps3eye::PS3EYECam::EOutputFormat::RGB)) {
        ELog(@"Camera init failed");
        _camera.reset();
        return kCMIOHardwareNotRunningError;
    }
    // Report the actual negotiated rate
    _fps = _camera->getFrameRate();
    DLog(@"camera initialized %ux%u @ %u fps", _camera->getWidth(), _camera->getHeight(), _fps);

    _camera->start();
    _camera->setLED(1);

    _stopRequested = false;
    _streaming = true;
    _captureThread = std::thread(captureThreadTrampoline, (__bridge void *)self);
    return kCMIOHardwareNoError;
}

- (OSStatus)stopStream {
    if (!_streaming) {
        return kCMIOHardwareNoError;
    }
    _stopRequested = true;

    // The capture loop is blocked in getFrameTimed(); stopping the camera
    // aborts the frame queue which wakes it up, then it sees _stopRequested.
    if (_camera) {
        _camera->stop();
        _camera->setLED(0);
    }
    if (_captureThread.joinable()) {
        _captureThread.join();
    }
    _streaming = false;
    if (_camera) {
        _camera.reset();
    }
    // Drain any stale buffers
    while (CMSimpleQueueGetCount(self.queue) > 0) {
        CMSampleBufferRef buf = (CMSampleBufferRef)CMSimpleQueueDequeue(self.queue);
        CFRelease(buf);
    }
    return kCMIOHardwareNoError;
}

#pragma mark - Capture loop

- (void)captureLoop {
    uint32_t w = _width;
    uint32_t h = _height;
    std::vector<uint8_t> rgb(w * h * 3);
    std::vector<uint8_t> uyvy(w * h * 2);

    while (!_stopRequested) {
        if (!_camera || !_camera->isStreaming()) {
            break;
        }
        // Blocks up to 200ms; returns false when stopping
        if (!_camera->getFrameTimed(rgb.data(), 200)) {
            continue;
        }

        // RGB -> UYVY (4:2:2) conversion, BT.601
        const uint8_t *src = rgb.data();
        uint8_t *dst = uyvy.data();
        for (uint32_t y = 0; y < h; y++) {
            for (uint32_t x = 0; x < w; x += 2) {
                const uint8_t *p0 = src + (y * w + x) * 3;
                const uint8_t *p1 = p0 + 3;
                int r0 = p0[0], g0 = p0[1], b0 = p0[2];
                int r1 = p1[0], g1 = p1[1], b1 = p1[2];
                // 4:2:2 chroma is sampled from the pair
                int r = (r0 + r1) / 2, g = (g0 + g1) / 2, b = (b0 + b1) / 2;
                int y0 = (66 * r0 + 129 * g0 + 25 * b0 + 128) >> 8;
                int y1 = (66 * r1 + 129 * g1 + 25 * b1 + 128) >> 8;
                int u = (-38 * r - 74 * g + 112 * b + 128) >> 8;
                int v = (112 * r - 94 * g - 18 * b + 128) >> 8;
                uint8_t *out = dst + (y * w + x) * 2;
                out[0] = (uint8_t)(u + 128);
                out[1] = (uint8_t)(y0 + 16);
                out[2] = (uint8_t)(v + 128);
                out[3] = (uint8_t)(y1 + 16);
            }
        }

        [self queueUYVYFrame:uyvy.data() width:w height:h];
    }
    DLog(@"capture thread exiting");
}

- (void)queueUYVYFrame:(const uint8_t *)data width:(uint32_t)w height:(uint32_t)h {
    if (CMSimpleQueueGetFullness(self.queue) >= 1.0) {
        // Consumer is slow; drop this frame
        return;
    }

    uint64_t hostTime = mach_absolute_time();

    // Timing: 600 is a common timescale used by Apple's samples; large scales
    // like NSEC_PER_SEC break recording in QuickTime.
    CMTimeScale scale = 600;
    CMSampleTimingInfo timingInfo;
    timingInfo.duration = CMTimeMake(scale, _fps * scale);
    timingInfo.presentationTimeStamp = CMTimeMake((hostTime / (double)NSEC_PER_SEC) * scale, scale);
    timingInfo.decodeTimeStamp = kCMTimeInvalid;

    OSStatus err = CMIOStreamClockPostTimingEvent(timingInfo.presentationTimeStamp, hostTime, true, self.clock);
    if (err != noErr) {
        ELog(@"CMIOStreamClockPostTimingEvent err %d", err);
    }

    // Build a pixel buffer in UYVY
    CVPixelBufferRef pixelBuffer = NULL;
    err = CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_422YpCbCr8, NULL, &pixelBuffer);
    if (err != noErr) {
        ELog(@"CVPixelBufferCreate err %d", err);
        return;
    }

    CVPixelBufferLockBaseAddress(pixelBuffer, 0);
    uint8_t *dest = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0);
    size_t destBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
    size_t srcBytesPerRow = w * 2;
    if (destBytesPerRow == srcBytesPerRow) {
        memcpy(dest, data, srcBytesPerRow * h);
    } else {
        for (uint32_t line = 0; line < h; line++) {
            memcpy(dest + line * destBytesPerRow, data + line * srcBytesPerRow, srcBytesPerRow);
        }
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, 0);

    CMFormatDescriptionRef format = NULL;
    err = CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixelBuffer, &format);
    if (err != noErr) {
        ELog(@"CMVideoFormatDescriptionCreateForImageBuffer err %d", err);
        CFRelease(pixelBuffer);
        return;
    }

    _sequenceNumber = CMIOGetNextSequenceNumber(_sequenceNumber);

    CMSampleBufferRef buffer = NULL;
    err = CMIOSampleBufferCreateForImageBuffer(kCFAllocatorDefault,
                                               pixelBuffer,
                                               format,
                                               &timingInfo,
                                               _sequenceNumber,
                                               kCMIOSampleBufferNoDiscontinuities,
                                               &buffer);
    CFRelease(pixelBuffer);
    CFRelease(format);
    if (err != noErr) {
        ELog(@"CMIOSampleBufferCreateForImageBuffer err %d", err);
        return;
    }

    CMSimpleQueueEnqueue(self.queue, buffer);

    if (_alteredProc != NULL) {
        _alteredProc(self.objectId, buffer, _alteredRefCon);
    }
}

#pragma mark - CMIOObject

- (UInt32)getPropertyDataSizeWithAddress:(CMIOObjectPropertyAddress)address qualifierDataSize:(UInt32)qualifierDataSize qualifierData:(const void *)qualifierData {
    switch (address.mSelector) {
        case kCMIOObjectPropertyName:
        case kCMIOObjectPropertyManufacturer:
        case kCMIOObjectPropertyElementName:
        case kCMIOObjectPropertyElementCategoryName:
        case kCMIOObjectPropertyElementNumberName:
            return sizeof(CFStringRef);
        case kCMIOStreamPropertyDirection:
        case kCMIOStreamPropertyTerminalType:
        case kCMIOStreamPropertyStartingChannel:
        case kCMIOStreamPropertyLatency:
            return sizeof(UInt32);
        case kCMIOStreamPropertyFormatDescriptions:
            return sizeof(CFArrayRef);
        case kCMIOStreamPropertyFormatDescription:
            return sizeof(CMFormatDescriptionRef);
        case kCMIOStreamPropertyFrameRate:
        case kCMIOStreamPropertyFrameRates:
        case kCMIOStreamPropertyMinimumFrameRate:
            return sizeof(Float64);
        case kCMIOStreamPropertyFrameRateRanges:
            return sizeof(AudioValueRange);
        case kCMIOStreamPropertyClock:
            return sizeof(CFTypeRef);
        default:
            DLog(@"PS3EyeDALStream unhandled getPropertyDataSizeWithAddress for %@",
                  [PS3EyeDALObjectStore stringFromPropertySelector:address.mSelector]);
    }
    return 0;
}

- (void)getPropertyDataWithAddress:(CMIOObjectPropertyAddress)address qualifierDataSize:(UInt32)qualifierDataSize qualifierData:(const void *)qualifierData dataSize:(UInt32)dataSize dataUsed:(UInt32 *)dataUsed data:(void *)data {
    switch (address.mSelector) {
        case kCMIOObjectPropertyName:
            *static_cast<CFStringRef *>(data) = CFSTR("PS3 Eye");
            *dataUsed = sizeof(CFStringRef);
            break;
        case kCMIOObjectPropertyManufacturer:
            *static_cast<CFStringRef *>(data) = CFSTR("Sony Computer Entertainment");
            *dataUsed = sizeof(CFStringRef);
            break;
        case kCMIOObjectPropertyElementName:
            *static_cast<CFStringRef *>(data) = CFSTR("PS3 Eye Stream");
            *dataUsed = sizeof(CFStringRef);
            break;
        case kCMIOObjectPropertyElementCategoryName:
            *static_cast<CFStringRef *>(data) = CFSTR("Camera");
            *dataUsed = sizeof(CFStringRef);
            break;
        case kCMIOObjectPropertyElementNumberName:
            *static_cast<CFStringRef *>(data) = CFSTR("0001");
            *dataUsed = sizeof(CFStringRef);
            break;
        case kCMIOStreamPropertyDirection:
            *static_cast<UInt32 *>(data) = 1; // output (capture)
            *dataUsed = sizeof(UInt32);
            break;
        case kCMIOStreamPropertyTerminalType:
            *static_cast<UInt32 *>(data) = 0;
            *dataUsed = sizeof(UInt32);
            break;
        case kCMIOStreamPropertyStartingChannel:
            *static_cast<UInt32 *>(data) = 1;
            *dataUsed = sizeof(UInt32);
            break;
        case kCMIOStreamPropertyLatency:
            *static_cast<UInt32 *>(data) = 0;
            *dataUsed = sizeof(UInt32);
            break;
        case kCMIOStreamPropertyFormatDescriptions: {
            CMVideoFormatDescriptionRef fmt = NULL;
            CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_422YpCbCr8, _width, _height, NULL, &fmt);
            CFArrayRef arr = CFArrayCreate(kCFAllocatorDefault, (const void **)&fmt, 1, &kCFTypeArrayCallBacks);
            *static_cast<CFArrayRef *>(data) = arr;
            *dataUsed = sizeof(CFArrayRef);
            CFRelease(fmt);
            break;
        }
        case kCMIOStreamPropertyFormatDescription: {
            CMVideoFormatDescriptionRef fmt = NULL;
            CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_422YpCbCr8, _width, _height, NULL, &fmt);
            *static_cast<CMFormatDescriptionRef *>(data) = fmt;
            *dataUsed = sizeof(CMFormatDescriptionRef);
            break;
        }
        case kCMIOStreamPropertyFrameRate:
        case kCMIOStreamPropertyFrameRates:
        case kCMIOStreamPropertyMinimumFrameRate:
            *static_cast<Float64 *>(data) = _fps;
            *dataUsed = sizeof(Float64);
            break;
        case kCMIOStreamPropertyFrameRateRanges: {
            AudioValueRange range;
            range.mMinimum = _fps;
            range.mMaximum = _fps;
            *static_cast<AudioValueRange *>(data) = range;
            *dataUsed = sizeof(AudioValueRange);
            break;
        }
        case kCMIOStreamPropertyClock:
            *static_cast<CFTypeRef *>(data) = self.clock;
            // The clock must be retained when returned (DAL contract)
            CFRetain(*static_cast<CFTypeRef *>(data));
            *dataUsed = sizeof(CFTypeRef);
            break;
        default:
            DLog(@"PS3EyeDALStream unhandled getPropertyDataWithAddress for %@",
                  [PS3EyeDALObjectStore stringFromPropertySelector:address.mSelector]);
            *dataUsed = 0;
    }
}

- (BOOL)hasPropertyWithAddress:(CMIOObjectPropertyAddress)address {
    switch (address.mSelector) {
        case kCMIOObjectPropertyName:
        case kCMIOObjectPropertyManufacturer:
        case kCMIOObjectPropertyElementName:
        case kCMIOObjectPropertyElementCategoryName:
        case kCMIOObjectPropertyElementNumberName:
        case kCMIOStreamPropertyDirection:
        case kCMIOStreamPropertyTerminalType:
        case kCMIOStreamPropertyStartingChannel:
        case kCMIOStreamPropertyLatency:
        case kCMIOStreamPropertyFormatDescriptions:
        case kCMIOStreamPropertyFormatDescription:
        case kCMIOStreamPropertyFrameRate:
        case kCMIOStreamPropertyFrameRates:
        case kCMIOStreamPropertyMinimumFrameRate:
        case kCMIOStreamPropertyFrameRateRanges:
        case kCMIOStreamPropertyClock:
            return true;
        default:
            return false;
    }
}

- (BOOL)isPropertySettableWithAddress:(CMIOObjectPropertyAddress)address {
    return false;
}

- (void)setPropertyDataWithAddress:(CMIOObjectPropertyAddress)address qualifierDataSize:(UInt32)qualifierDataSize qualifierData:(const void *)qualifierData dataSize:(UInt32)dataSize data:(const void *)data {
    DLog(@"PS3EyeDALStream unhandled setPropertyDataWithAddress for %@",
          [PS3EyeDALObjectStore stringFromPropertySelector:address.mSelector]);
}

@end
