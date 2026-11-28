#import <Foundation/Foundation.h>

FOUNDATION_EXPORT int NativeHelloFrameworkValue(void);

@interface NativeHelloFramework : NSObject
+ (NSString *)message;
@end
