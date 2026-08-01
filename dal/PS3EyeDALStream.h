//
//  PS3EyeDALStream.h
//  PS3Eye DAL plugin
//
#import <Foundation/Foundation.h>
#import "PS3EyeDALObjectStore.h"

NS_ASSUME_NONNULL_BEGIN

@interface PS3EyeDALStream : NSObject <PS3EyeCMIOObject>

@property CMIOStreamID objectId;

- (instancetype)init;

- (CMSimpleQueueRef)copyBufferQueueWithAlteredProc:(CMIODeviceStreamQueueAlteredProc)alteredProc alteredRefCon:(void *)alteredRefCon;

// Start/stop the underlying camera capture thread.
- (OSStatus)startStream;
- (OSStatus)stopStream;

@end

NS_ASSUME_NONNULL_END
