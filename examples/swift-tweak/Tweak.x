#import <Foundation/Foundation.h>
#import "SwiftTweak-Swift.h"

%ctor {
    NSLog(@"%@", [TheosSwiftGreeter message]);
}
