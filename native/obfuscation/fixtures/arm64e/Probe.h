#ifndef THEOSMAKE_ARM64E_PROBE_H
#define THEOSMAKE_ARM64E_PROBE_H

#define PROBE_EXPORT __attribute__((visibility("default"), used, noinline))

#ifdef __cplusplus
extern "C" {
#endif

PROBE_EXPORT int NativeArm64eAdd(int value);
PROBE_EXPORT int NativeArm64eCallFunction(int value);
PROBE_EXPORT const char *NativeArm64eLibrootProbe(unsigned int choice);
PROBE_EXPORT int NativeArm64eVirtualProbe(int choice, int value);

#ifdef __cplusplus
}
#endif

#endif
