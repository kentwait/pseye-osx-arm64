//
//  PS3EyeDALObjectStore.mm
//  PS3Eye DAL plugin
//
#import "PS3EyeDALObjectStore.h"

#import "PS3EyeDALLogging.h"

@implementation PS3EyeDALObjectStore {
    NSMutableDictionary<NSNumber *, NSObject<PS3EyeCMIOObject> *> *_objects;
}

+ (PS3EyeDALObjectStore *)sharedStore {
    static PS3EyeDALObjectStore *sStore = nil;
    static dispatch_once_t sOnceToken;
    dispatch_once(&sOnceToken, ^{
        sStore = [[PS3EyeDALObjectStore alloc] init];
    });
    return sStore;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _objects = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)setObject:(NSObject<PS3EyeCMIOObject> *)object forObjectId:(CMIOObjectID)objectId {
    _objects[@(objectId)] = object;
}

+ (NSObject<PS3EyeCMIOObject> *)objectWithId:(CMIOObjectID)objectId {
    return [[PS3EyeDALObjectStore sharedStore]->_objects objectForKey:@(objectId)];
}

+ (NSString *)stringFromPropertySelector:(CMIOObjectPropertySelector)selector {
    char buf[5] = {0};
    buf[0] = (selector >> 24) & 0xFF;
    buf[1] = (selector >> 16) & 0xFF;
    buf[2] = (selector >> 8) & 0xFF;
    buf[3] = selector & 0xFF;
    return [NSString stringWithFormat:@"'%s'", buf];
}

@end
