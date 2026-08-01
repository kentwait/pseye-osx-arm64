//
//  PS3EyeDALDevice.h
//  PS3Eye DAL plugin
//
#import <Foundation/Foundation.h>
#import "PS3EyeDALObjectStore.h"

NS_ASSUME_NONNULL_BEGIN

@interface PS3EyeDALDevice : NSObject <PS3EyeCMIOObject>

@property CMIOObjectID objectId;
@property CMIOObjectID pluginId;
@property CMIOObjectID streamId;

@end

NS_ASSUME_NONNULL_END
