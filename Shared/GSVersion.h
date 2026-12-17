#pragma once
#import <Foundation/Foundation.h>

#ifndef GS_PACKAGE_VERSION
#define GS_PACKAGE_VERSION "0.3.1"
#endif
#ifndef GS_BUILD_COMMIT
#define GS_BUILD_COMMIT "local"
#endif
#ifndef GS_BUILD_DATE
#define GS_BUILD_DATE "unknown"
#endif

static inline NSString *GSPluginVersionString(void) {
    return [NSString stringWithFormat:@"v%s-custom (%s · %s)", GS_PACKAGE_VERSION, GS_BUILD_COMMIT,
                                      GS_BUILD_DATE];
}
