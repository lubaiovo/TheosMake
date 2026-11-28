#import "Headers/NativeHelloFramework.h"
#import "CompatConfig.h"

int NativeHelloFrameworkValue(void) { return COMPAT_VALUE; }

@implementation NativeHelloFramework
+ (NSString *)message {
    return [NSString stringWithFormat:@"TheosMake framework %d", COMPAT_VALUE];
}
@end
