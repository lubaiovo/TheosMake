#include "Probe.h"

class NativeArm64eOperation {
public:
    virtual int apply(int value) = 0;
};

class NativeArm64eAdder : public NativeArm64eOperation {
public:
    __attribute__((noinline)) int apply(int value) override {
        return NativeArm64eCallFunction(value);
    }
};

class NativeArm64eMultiplier : public NativeArm64eOperation {
public:
    __attribute__((noinline)) int apply(int value) override {
        return value * 3;
    }
};

static NativeArm64eAdder adder;
static NativeArm64eMultiplier multiplier;

/* Keep the virtual call in a separate, externally visible function so the
 * fixture exercises authenticated vtable dispatch at release optimization. */
__attribute__((visibility("default"), used, noinline))
int NativeArm64eApplyVirtual(NativeArm64eOperation *operation, int value) {
    return operation->apply(value);
}

PROBE_EXPORT int NativeArm64eVirtualProbe(int choice, int value) {
    NativeArm64eOperation *operation = choice ?
        static_cast<NativeArm64eOperation *>(&adder) :
        static_cast<NativeArm64eOperation *>(&multiplier);
    return NativeArm64eApplyVirtual(operation, value);
}
