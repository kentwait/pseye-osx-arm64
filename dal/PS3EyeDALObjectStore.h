//
//  PS3EyeDALObjectStore.h
//  PS3Eye DAL plugin
//
//  Maps CMIOObjectIDs to the Objective-C objects that back them.
//  Architecture modeled on obs-mac-virtualcam (GPLv2, John Boiles).
//
#import <Foundation/Foundation.h>
#import <CoreMediaIO/CMIOHardwarePlugIn.h>

NS_ASSUME_NONNULL_BEGIN

@protocol PS3EyeCMIOObject

- (BOOL)hasPropertyWithAddress:(CMIOObjectPropertyAddress)address;
- (BOOL)isPropertySettableWithAddress:(CMIOObjectPropertyAddress)address;
- (UInt32)getPropertyDataSizeWithAddress:(CMIOObjectPropertyAddress)address qualifierDataSize:(UInt32)qualifierDataSize qualifierData:(const void*)qualifierData;
- (void)getPropertyDataWithAddress:(CMIOObjectPropertyAddress)address qualifierDataSize:(UInt32)qualifierDataSize qualifierData:(const void*)qualifierData dataSize:(UInt32)dataSize dataUsed:(UInt32 *)dataUsed data:(void *)data;
- (void)setPropertyDataWithAddress:(CMIOObjectPropertyAddress)address qualifierDataSize:(UInt32)qualifierDataSize qualifierData:(const void*)qualifierData dataSize:(UInt32)dataSize data:(const void*)data;

@end

@interface PS3EyeDALObjectStore : NSObject

+ (PS3EyeDALObjectStore *)sharedStore;
+ (NSObject<PS3EyeCMIOObject> *)objectWithId:(CMIOObjectID)objectId;
+ (NSString *)stringFromPropertySelector:(CMIOObjectPropertySelector)selector;

- (void)setObject:(NSObject<PS3EyeCMIOObject> *)object forObjectId:(CMIOObjectID)objectId;

@end

NS_ASSUME_NONNULL_END
