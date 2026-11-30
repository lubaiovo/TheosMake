#import <Foundation/Foundation.h>

extern "C" __attribute__((noinline)) const char *HikariCString(unsigned n) {
    return n ? "THEOS_HIKARI_IOS_CSTRING_ONE" : "THEOS_HIKARI_IOS_CSTRING_ZERO";
}

@interface HikariProbe : NSObject
+ (NSString *)message;
@end
@implementation HikariProbe
+ (void)load {
    // A +load method can run before ordinary module constructors.
    NSLog(@"%s", HikariCString(1));
}
+ (NSString *)message { return @"THEOS_HIKARI_OBJC_METADATA_MUST_BE_INTACT"; }
@end

struct LargeIOS { unsigned long long value[5]; };
extern "C" __attribute__((noinline)) LargeIOS HikariAggregate(LargeIOS x, int n) {
    for (int i = 0; i < 5; ++i) x.value[i] += n;
    return x;
}

struct VTableProbe {
    virtual int read() const { return 41; }
    virtual ~VTableProbe() {}
};
const VTableProbe HikariConstantVptr;

extern "C" __attribute__((noinline)) int HikariVirtual(const VTableProbe *p) {
    return p->read();
}

extern "C" __attribute__((noinline)) int HikariThrow(int n) {
    try { if (n < 0) throw n; return n * 3; }
    catch (int x) { return -x; }
}

extern "C" __attribute__((noinline)) int HikariConditionalBranch(volatile int *p) {
    // Both arms have observable volatile accesses: backend must retain the
    // two-destination indirect branch instead of folding an empty CFG edge.
    if (*p < 17) { *p += 4; return *p * 3; }
    *p -= 2;
    return *p / 7;
}

extern "C" int HikariEntry(int n) {
    LargeIOS x = {{1,2,3,4,5}};
    return (int)HikariAggregate(x, n).value[2] + HikariVirtual(&HikariConstantVptr)
         + HikariThrow(n) + HikariCString(n)[0] + (int)[[HikariProbe message] length];
}
