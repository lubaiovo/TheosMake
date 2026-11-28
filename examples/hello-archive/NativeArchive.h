#pragma once

#define NATIVE_ARCHIVE_BIAS 3

#ifdef __cplusplus
extern "C" {
#endif

__attribute__((visibility("default"))) int NativeArchiveAdd(int left, int right);
__attribute__((visibility("default"))) int NativeArchiveMultiply(int left, int right);

#ifdef __cplusplus
}
#endif
