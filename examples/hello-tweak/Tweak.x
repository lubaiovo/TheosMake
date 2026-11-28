#import <Foundation/Foundation.h>
#include "Helpers.h"

// A build fixture. The hook preserves the original return value.
%hook NSProcessInfo
- (NSString *)processName {
    (void)theosmake_add(20, 22);
    return %orig;
}
%end
