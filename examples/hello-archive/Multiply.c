#include "NativeArchive.h"

int NativeArchiveMultiply(int left, int right) {
    return left * right + NATIVE_ARCHIVE_BIAS;
}
