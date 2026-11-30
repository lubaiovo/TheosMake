#import <Foundation/Foundation.h>
#include "Probe.h"

@interface NativeArm64eObject : NSObject
- (NSString *)render:(int)value;
@end

@implementation NativeArm64eObject
- (NSString *)render:(int)value {
    return [NSString stringWithFormat:@"arm64e:%d", value];
}
@end

extern "C" PROBE_EXPORT NSString *NativeArm64eObjectProbe(int value) {
    NativeArm64eObject *object = [[NativeArm64eObject alloc] init];
    return [object render:NativeArm64eVirtualProbe(value & 1, value)];
}

extern "C" PROBE_EXPORT int NativeArm64eInvokeBlock(int (^handler)(int), int value) {
    return handler(value);
}

extern "C" PROBE_EXPORT int NativeArm64eBlockProbe(int seed, int value) {
    int (^handler)(int) = ^(int input) {
        return NativeArm64eCallFunction(input) + seed;
    };
    return NativeArm64eInvokeBlock(handler, value);
}
