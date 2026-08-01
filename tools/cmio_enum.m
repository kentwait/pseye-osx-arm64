// cmio_enum: enumerate CMIO devices/streams the same way apps do.
// Compile: clang -fobjc-arc -framework CoreMediaIO -framework CoreFoundation cmio_enum.m -o cmio_enum
#import <Foundation/Foundation.h>
#import <CoreMediaIO/CMIOHardware.h>
#import <CoreMediaIO/CMIOHardwareObject.h>
#import <CoreMediaIO/CMIOHardwareDevice.h>
#import <CoreMediaIO/CMIOHardwareStream.h>

static NSString *StringProperty(CMIOObjectID obj, CMIOObjectPropertySelector selector) {
    CFStringRef value = NULL;
    UInt32 dataUsed = 0;
    CMIOObjectPropertyAddress addr = { selector, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
    OSStatus err = CMIOObjectGetPropertyData(obj, &addr, 0, NULL, sizeof(CFStringRef), &dataUsed, &value);
    if (err != noErr || !value) return @"(none)";
    return (__bridge NSString *)value;
}

static UInt32 UInt32Property(CMIOObjectID obj, CMIOObjectPropertySelector selector) {
    UInt32 value = 0;
    UInt32 dataUsed = 0;
    CMIOObjectPropertyAddress addr = { selector, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
    CMIOObjectGetPropertyData(obj, &addr, 0, NULL, sizeof(UInt32), &dataUsed, &value);
    return value;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Enumerate all CMIO devices
        CMIOObjectPropertyAddress addr = { kCMIOHardwarePropertyDevices, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
        UInt32 dataSize = 0;
        OSStatus err = CMIOObjectGetPropertyDataSize(kCMIOObjectSystemObject, &addr, 0, NULL, &dataSize);
        if (err != noErr) {
            NSLog(@"CMIOObjectGetPropertyDataSize err %d", err);
            return 1;
        }
        UInt32 count = dataSize / sizeof(CMIODeviceID);
        CMIODeviceID *devIds = malloc(dataSize);
        err = CMIOObjectGetPropertyData(kCMIOObjectSystemObject, &addr, 0, NULL, dataSize, &dataSize, devIds);
        if (err != noErr) {
            NSLog(@"CMIOObjectGetPropertyData err %d", err);
            return 1;
        }
        count = dataSize / sizeof(CMIODeviceID);
        NSLog(@"Found %u CMIO devices", (unsigned)count);
        for (UInt32 i = 0; i < count; i++) {
            CMIODeviceID dev = devIds[i];
            NSString *name = StringProperty(dev, kCMIOObjectPropertyName);
            NSString *uid = StringProperty(dev, kCMIODevicePropertyDeviceUID);
            UInt32 transport = UInt32Property(dev, kCMIODevicePropertyTransportType);
            NSLog(@"  device[%u]: %@ uid=%@ transport=0x%x", (unsigned)i, name, uid, (unsigned)transport);

            // streams
            CMIOObjectPropertyAddress saddr = { kCMIODevicePropertyStreams, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
            UInt32 ssize = 0;
            if (CMIOObjectGetPropertyDataSize(dev, &saddr, 0, NULL, &ssize) == noErr && ssize > 0) {
                CMIOStreamID *streams = malloc(ssize);
                UInt32 used = 0;
                if (CMIOObjectGetPropertyData(dev, &saddr, 0, NULL, ssize, &used, streams) == noErr) {
                    UInt32 nstreams = used / sizeof(CMIOStreamID);
                    for (UInt32 s = 0; s < nstreams; s++) {
                        NSString *sname = StringProperty(streams[s], kCMIOObjectPropertyName);
                        UInt32 dir = UInt32Property(streams[s], kCMIOStreamPropertyDirection);
                        NSLog(@"    stream[%u]: %@ direction=%u", (unsigned)s, sname, (unsigned)dir);
                    }
                }
                free(streams);
            }
        }
        free(devIds);
    }
    return 0;
}
