#ifndef PS3EyeDALLogging_h
#define PS3EyeDALLogging_h

#include "PS3EyeDALDefines.h"

#define DLog(fmt, ...) NSLog((PLUGIN_NAME @"(DAL): " fmt), ##__VA_ARGS__)
#define DLogFunc(fmt, ...) NSLog((PLUGIN_NAME @"(DAL): %s " fmt), __FUNCTION__, ##__VA_ARGS__)
#define ELog(fmt, ...) NSLog((PLUGIN_NAME @"(DAL): " fmt), ##__VA_ARGS__)

#endif /* PS3EyeDALLogging_h */
