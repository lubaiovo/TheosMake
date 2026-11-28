#import <Foundation/Foundation.h>
#import "CompatConfig.h"

@interface NativeHelloBundle : NSObject
+ (NSString *)message;
@end

@implementation NativeHelloBundle
+ (NSString *)message {
    return [NSString stringWithFormat:@"TheosMake bundle %d", COMPAT_VALUE];
}
@end

__attribute__((visibility("default")))
int NativeHelloBundleValue(void) { return COMPAT_VALUE; }
