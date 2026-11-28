#include "NativeArchive.h"

int NativeArchiveAdd(int left, int right) {
    return left + right + NATIVE_ARCHIVE_BIAS;
}
