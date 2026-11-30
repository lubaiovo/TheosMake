#include "Probe.h"
#include <libroot.h>

PROBE_EXPORT int NativeArm64eAdd(int value) { return value + 17; }

/* A stored, mutable function pointer keeps an authenticated data relocation
 * and an indirect call in the arm64e object. */
__attribute__((visibility("default"), used))
int (*volatile NativeArm64eFunctionPointer)(int) = NativeArm64eAdd;

PROBE_EXPORT int NativeArm64eCallFunction(int value) {
    return NativeArm64eFunctionPointer(value);
}

typedef const char *(*RootGetter)(void);
static RootGetter volatile rootGetters[] = {
    libroot_dyn_get_root_prefix,
    libroot_dyn_get_jbroot_prefix,
    libroot_dyn_get_boot_uuid
};

/* These are real retained libroot calls, rather than header-only macros.
 * All three hidden definitions must resolve from the chosen ABI archive. */
PROBE_EXPORT const char *NativeArm64eLibrootProbe(unsigned int choice) {
    return rootGetters[choice % 3]();
}
