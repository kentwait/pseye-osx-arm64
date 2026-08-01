//
//  PS3EyeDALPlugInInterface.mm
//  PS3Eye DAL plugin
//
//  Implements the CMIOHardwarePlugIn vtable. The vtable layout is dictated by
//  Apple's CMIOHardwarePlugIn.h; the object routing follows the pattern used by
//  obs-mac-virtualcam (GPLv2, John Boiles) and Apple's own DAL sample code.
//
#import "PS3EyeDALPlugInInterface.h"

#import <CoreFoundation/CFUUID.h>

#import "PS3EyeDALLogging.h"
#import "PS3EyeDALObjectStore.h"
#import "PS3EyeDALDevice.h"
#import "PS3EyeDALStream.h"

#pragma mark Plug-In Operations

static UInt32 sRefCount = 0;

ULONG HardwarePlugIn_AddRef(CMIOHardwarePlugInRef self) {
    sRefCount += 1;
    return sRefCount;
}

ULONG HardwarePlugIn_Release(CMIOHardwarePlugInRef self) {
    sRefCount -= 1;
    return sRefCount;
}

HRESULT HardwarePlugIn_QueryInterface(CMIOHardwarePlugInRef self, REFIID uuid, LPVOID *interface) {
    if (!interface) {
        return E_POINTER;
    }
    *interface = NULL;

    CFUUIDRef cfUuid = CFUUIDCreateFromUUIDBytes(kCFAllocatorDefault, uuid);
    CFStringRef uuidString = CFUUIDCreateString(NULL, cfUuid);
    CFStringRef hardwarePluginUuid = CFUUIDCreateString(NULL, kCMIOHardwarePlugInInterfaceID);

    if (CFEqual(uuidString, hardwarePluginUuid)) {
        sRefCount += 1;
        *interface = PS3EyeDALPlugInRef();
        CFRelease(cfUuid);
        CFRelease(uuidString);
        CFRelease(hardwarePluginUuid);
        return kCMIOHardwareNoError;
    }

    CFRelease(cfUuid);
    CFRelease(uuidString);
    CFRelease(hardwarePluginUuid);
    return E_NOINTERFACE;
}

// Deprecated in favor of InitializeWithObjectID
OSStatus HardwarePlugIn_Initialize(CMIOHardwarePlugInRef self) {
    return kCMIOHardwareUnspecifiedError;
}

OSStatus HardwarePlugIn_InitializeWithObjectID(CMIOHardwarePlugInRef self, CMIOObjectID objectID) {
    OSStatus error = kCMIOHardwareNoError;

    PS3EyeDALDevice *device = [[PS3EyeDALDevice alloc] init];
    CMIOObjectID deviceId;
    error = CMIOObjectCreate(PS3EyeDALPlugInRef(), kCMIOObjectSystemObject, kCMIODeviceClassID, &deviceId);
    if (error != noErr) {
        ELog(@"CMIOObjectCreate device err %d", error);
        return error;
    }
    device.objectId = deviceId;
    device.pluginId = objectID;
    [[PS3EyeDALObjectStore sharedStore] setObject:device forObjectId:deviceId];

    PS3EyeDALStream *stream = [[PS3EyeDALStream alloc] init];
    CMIOObjectID streamId;
    error = CMIOObjectCreate(PS3EyeDALPlugInRef(), deviceId, kCMIOStreamClassID, &streamId);
    if (error != noErr) {
        ELog(@"CMIOObjectCreate stream err %d", error);
        return error;
    }
    stream.objectId = streamId;
    [[PS3EyeDALObjectStore sharedStore] setObject:stream forObjectId:streamId];
    device.streamId = streamId;

    // Publish the device to the system
    error = CMIOObjectsPublishedAndDied(PS3EyeDALPlugInRef(), kCMIOObjectSystemObject, 1, &deviceId, 0, NULL);
    if (error != kCMIOHardwareNoError) {
        ELog(@"CMIOObjectsPublishedAndDied device err %d", error);
        return error;
    }

    // Publish the stream under the device
    error = CMIOObjectsPublishedAndDied(PS3EyeDALPlugInRef(), deviceId, 1, &streamId, 0, NULL);
    if (error != kCMIOHardwareNoError) {
        ELog(@"CMIOObjectsPublishedAndDied stream err %d", error);
        return error;
    }

    return error;
}

OSStatus HardwarePlugIn_Teardown(CMIOHardwarePlugInRef self) {
    // Stream stops itself via dealloc when the plugin is torn down.
    return kCMIOHardwareNoError;
}

#pragma mark CMIOObject Operations

void HardwarePlugIn_ObjectShow(CMIOHardwarePlugInRef self, CMIOObjectID objectID) {
}

Boolean HardwarePlugIn_ObjectHasProperty(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress *address) {
    NSObject<PS3EyeCMIOObject> *object = [PS3EyeDALObjectStore objectWithId:objectID];
    if (object == nil) {
        return false;
    }
    return [object hasPropertyWithAddress:*address];
}

OSStatus HardwarePlugIn_ObjectIsPropertySettable(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress *address, Boolean *isSettable) {
    NSObject<PS3EyeCMIOObject> *object = [PS3EyeDALObjectStore objectWithId:objectID];
    if (object == nil) {
        return kCMIOHardwareBadObjectError;
    }
    *isSettable = [object isPropertySettableWithAddress:*address];
    return kCMIOHardwareNoError;
}

OSStatus HardwarePlugIn_ObjectGetPropertyDataSize(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress *address, UInt32 qualifierDataSize, const void *qualifierData, UInt32 *dataSize) {
    NSObject<PS3EyeCMIOObject> *object = [PS3EyeDALObjectStore objectWithId:objectID];
    if (object == nil) {
        return kCMIOHardwareBadObjectError;
    }
    *dataSize = [object getPropertyDataSizeWithAddress:*address qualifierDataSize:qualifierDataSize qualifierData:qualifierData];
    return kCMIOHardwareNoError;
}

OSStatus HardwarePlugIn_ObjectGetPropertyData(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress *address, UInt32 qualifierDataSize, const void *qualifierData, UInt32 dataSize, UInt32 *dataUsed, void *data) {
    NSObject<PS3EyeCMIOObject> *object = [PS3EyeDALObjectStore objectWithId:objectID];
    if (object == nil) {
        return kCMIOHardwareBadObjectError;
    }
    [object getPropertyDataWithAddress:*address qualifierDataSize:qualifierDataSize qualifierData:qualifierData dataSize:dataSize dataUsed:dataUsed data:data];
    return kCMIOHardwareNoError;
}

OSStatus HardwarePlugIn_ObjectSetPropertyData(CMIOHardwarePlugInRef self, CMIOObjectID objectID, const CMIOObjectPropertyAddress *address, UInt32 qualifierDataSize, const void *qualifierData, UInt32 dataSize, const void *data) {
    NSObject<PS3EyeCMIOObject> *object = [PS3EyeDALObjectStore objectWithId:objectID];
    if (object == nil) {
        return kCMIOHardwareBadObjectError;
    }
    [object setPropertyDataWithAddress:*address qualifierDataSize:qualifierDataSize qualifierData:qualifierData dataSize:dataSize data:data];
    return kCMIOHardwareNoError;
}

#pragma mark CMIODevice Operations

OSStatus HardwarePlugIn_DeviceStartStream(CMIOHardwarePlugInRef self, CMIODeviceID deviceID, CMIOStreamID streamID) {
    PS3EyeDALStream *stream = (PS3EyeDALStream *)[PS3EyeDALObjectStore objectWithId:streamID];
    if (stream == nil) {
        return kCMIOHardwareBadObjectError;
    }
    return [stream startStream];
}

OSStatus HardwarePlugIn_DeviceStopStream(CMIOHardwarePlugInRef self, CMIODeviceID deviceID, CMIOStreamID streamID) {
    PS3EyeDALStream *stream = (PS3EyeDALStream *)[PS3EyeDALObjectStore objectWithId:streamID];
    if (stream == nil) {
        return kCMIOHardwareBadObjectError;
    }
    return [stream stopStream];
}

OSStatus HardwarePlugIn_DeviceSuspend(CMIOHardwarePlugInRef self, CMIODeviceID deviceID) {
    return kCMIOHardwareNoError;
}

OSStatus HardwarePlugIn_DeviceResume(CMIOHardwarePlugInRef self, CMIODeviceID deviceID) {
    return kCMIOHardwareNoError;
}

OSStatus HardwarePlugIn_DeviceProcessAVCCommand(CMIOHardwarePlugInRef self, CMIODeviceID deviceID, CMIODeviceAVCCommand *ioAVCCommand) {
    return kCMIOHardwareNoError;
}

OSStatus HardwarePlugIn_DeviceProcessRS422Command(CMIOHardwarePlugInRef self, CMIODeviceID deviceID, CMIODeviceRS422Command *ioRS422Command) {
    return kCMIOHardwareNoError;
}

#pragma mark CMIOStream Operations

OSStatus HardwarePlugIn_StreamCopyBufferQueue(CMIOHardwarePlugInRef self, CMIOStreamID streamID, CMIODeviceStreamQueueAlteredProc queueAlteredProc, void *queueAlteredRefCon, CMSimpleQueueRef *queue) {
    PS3EyeDALStream *stream = (PS3EyeDALStream *)[PS3EyeDALObjectStore objectWithId:streamID];
    if (stream == nil) {
        return kCMIOHardwareBadObjectError;
    }
    *queue = [stream copyBufferQueueWithAlteredProc:queueAlteredProc alteredRefCon:queueAlteredRefCon];
    return kCMIOHardwareNoError;
}

OSStatus HardwarePlugIn_StreamDeckPlay(CMIOHardwarePlugInRef self, CMIOStreamID streamID) {
    return kCMIOHardwareIllegalOperationError;
}

OSStatus HardwarePlugIn_StreamDeckStop(CMIOHardwarePlugInRef self, CMIOStreamID streamID) {
    return kCMIOHardwareIllegalOperationError;
}

OSStatus HardwarePlugIn_StreamDeckJog(CMIOHardwarePlugInRef self, CMIOStreamID streamID, SInt32 speed) {
    return kCMIOHardwareIllegalOperationError;
}

OSStatus HardwarePlugIn_StreamDeckCueTo(CMIOHardwarePlugInRef self, CMIOStreamID streamID, Float64 requestedTimecode, Boolean playOnCue) {
    return kCMIOHardwareIllegalOperationError;
}

static CMIOHardwarePlugInInterface sInterface = {
    // Padding for COM
    NULL,

    // IUnknown Routines
    (HRESULT(*)(void *, CFUUIDBytes, void **))HardwarePlugIn_QueryInterface,
    (ULONG(*)(void *))HardwarePlugIn_AddRef,
    (ULONG(*)(void *))HardwarePlugIn_Release,

    // DAL Plug-In Routines
    HardwarePlugIn_Initialize,
    HardwarePlugIn_InitializeWithObjectID,
    HardwarePlugIn_Teardown,
    HardwarePlugIn_ObjectShow,
    HardwarePlugIn_ObjectHasProperty,
    HardwarePlugIn_ObjectIsPropertySettable,
    HardwarePlugIn_ObjectGetPropertyDataSize,
    HardwarePlugIn_ObjectGetPropertyData,
    HardwarePlugIn_ObjectSetPropertyData,
    HardwarePlugIn_DeviceSuspend,
    HardwarePlugIn_DeviceResume,
    HardwarePlugIn_DeviceStartStream,
    HardwarePlugIn_DeviceStopStream,
    HardwarePlugIn_DeviceProcessAVCCommand,
    HardwarePlugIn_DeviceProcessRS422Command,
    HardwarePlugIn_StreamCopyBufferQueue,
    HardwarePlugIn_StreamDeckPlay,
    HardwarePlugIn_StreamDeckStop,
    HardwarePlugIn_StreamDeckJog,
    HardwarePlugIn_StreamDeckCueTo
};

static CMIOHardwarePlugInInterface *sInterfacePtr = &sInterface;
static CMIOHardwarePlugInRef sPS3EyeDALPlugInRef = &sInterfacePtr;

CMIOHardwarePlugInRef PS3EyeDALPlugInRef(void) {
    return sPS3EyeDALPlugInRef;
}
