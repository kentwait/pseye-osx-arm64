//
//  PS3EyeDALPlugInMain.mm
//  PS3Eye DAL plugin
//
//  Entry point called by CoreMediaIO when the plugin bundle is loaded.
//  The symbol name must match the CFPlugInFactories value in Info.plist.
//
#import <CoreMediaIO/CMIOHardwarePlugin.h>

#import "PS3EyeDALPlugInInterface.h"
#import "PS3EyeDALLogging.h"
#import "PS3EyeDALDefines.h"

extern "C" {
    void *PS3EyeDALPlugInMain(CFAllocatorRef allocator, CFUUIDRef requestedTypeUUID) {
        DLogFunc(@"version=%@", PLUGIN_VERSION);
        if (!CFEqual(requestedTypeUUID, kCMIOHardwarePlugInTypeID)) {
            return 0;
        }
        return PS3EyeDALPlugInRef();
    }
}
