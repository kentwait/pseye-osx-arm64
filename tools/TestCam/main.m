//
//  main.m — PS3 Eye DAL plugin test harness.
//  Enumerates CMIO + AVFoundation devices and writes results to
//  /tmp/pseye_test_result.txt so we can verify from the shell.
//
#import <Foundation/Foundation.h>
#import <CoreMediaIO/CMIOHardware.h>
#import <CoreMediaIO/CMIOHardwareObject.h>
#import <CoreMediaIO/CMIOHardwareDevice.h>
#import <CoreMediaIO/CMIOHardwareStream.h>
#import <AVFoundation/AVFoundation.h>

static NSString *StringProperty(CMIOObjectID obj, CMIOObjectPropertySelector selector) {
    CFStringRef value = NULL;
    UInt32 dataUsed = 0;
    CMIOObjectPropertyAddress addr = { selector, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
    if (CMIOObjectGetPropertyData(obj, &addr, 0, NULL, sizeof(CFStringRef), &dataUsed, &value) == noErr && value) {
        return (__bridge NSString *)value;
    }
    return @"(none)";
}

static NSString *UInt32Property(CMIOObjectID obj, CMIOObjectPropertySelector selector) {
    UInt32 value = 0;
    UInt32 dataUsed = 0;
    CMIOObjectPropertyAddress addr = { selector, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
    if (CMIOObjectGetPropertyData(obj, &addr, 0, NULL, sizeof(UInt32), &dataUsed, &value) == noErr) {
        return [NSString stringWithFormat:@"0x%x", (unsigned)value];
    }
    return @"(none)";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSMutableString *out = [NSMutableString string];

        // Request camera permission explicitly (triggers TCC prompt)
        AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
        [out appendFormat:@"TCC camera auth before request: %ld\n", (long)status];
        if (status == AVAuthorizationStatusNotDetermined) {
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
                [out appendFormat:@"requestAccess granted: %d\n", granted];
                dispatch_semaphore_signal(sem);
            }];
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
        }
        [out appendFormat:@"TCC camera auth after request: %ld\n",
              (long)[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]];

        // CMIO enumeration
        CMIOObjectPropertyAddress addr = { kCMIOHardwarePropertyDevices, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
        UInt32 dataSize = 0;
        OSStatus err = CMIOObjectGetPropertyDataSize(kCMIOObjectSystemObject, &addr, 0, NULL, &dataSize);
        [out appendFormat:@"CMIO devices dataSize: %u (err %d)\n", (unsigned)dataSize, (int)err];
        if (err == noErr && dataSize > 0) {
            CMIODeviceID *devIds = malloc(dataSize);
            UInt32 used = 0;
            err = CMIOObjectGetPropertyData(kCMIOObjectSystemObject, &addr, 0, NULL, dataSize, &used, devIds);
            if (err == noErr) {
                UInt32 count = used / sizeof(CMIODeviceID);
                [out appendFormat:@"Found %u CMIO devices:\n", (unsigned)count];
                for (UInt32 i = 0; i < count; i++) {
                    [out appendFormat:@"  device[%u] name=%@ uid=%@ transport=%@\n",
                          (unsigned)i,
                          StringProperty(devIds[i], kCMIOObjectPropertyName),
                          StringProperty(devIds[i], kCMIODevicePropertyDeviceUID),
                          UInt32Property(devIds[i], kCMIODevicePropertyTransportType)];
                }
            } else {
                [out appendFormat:@"CMIOObjectGetPropertyData err %d\n", (int)err];
            }
            free(devIds);
        }

        // AVFoundation enumeration
        [out appendFormat:@"\nAVCaptureDevice discovery:\n"];
        AVCaptureDeviceDiscoverySession *session =
            [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[
                AVCaptureDeviceTypeBuiltInWideAngleCamera,
                AVCaptureDeviceTypeExternalUnknown,
            ] mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified];
        for (AVCaptureDevice *d in session.devices) {
            [out appendFormat:@"  video device: %@ uid=%@\n", d.localizedName, d.uniqueID];
        }

        [out writeToFile:@"/tmp/pseye_test_result.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSLog(@"RESULT:\n%@", out);
    }
    return 0;
}
