/* UTF-8 directory enumeration using native Windows APIs. */
#include "dirent.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

struct theosmake_dir {
    HANDLE handle;
    wchar_t *pattern;
    WIN32_FIND_DATAW data;
    int first;
    int finished;
    struct dirent entry;
};

static void directory_error(DWORD code) {
    switch (code) {
    case ERROR_FILE_NOT_FOUND: case ERROR_PATH_NOT_FOUND: errno = ENOENT; break;
    case ERROR_ACCESS_DENIED: errno = EACCES; break;
    case ERROR_DIRECTORY: errno = ENOTDIR; break;
    default: errno = EIO; break;
    }
}

DIR *opendir(const char *path) {
    int length;
    DWORD attributes;
    DIR *dir;
    if (!path || !*path) { errno = ENOENT; return NULL; }
    length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    if (!length) { errno = EILSEQ; return NULL; }
    dir = (DIR *)calloc(1, sizeof(*dir));
    if (!dir) { errno = ENOMEM; return NULL; }
    dir->pattern = (wchar_t *)calloc((size_t)length + 3, sizeof(wchar_t));
    if (!dir->pattern) { free(dir); errno = ENOMEM; return NULL; }
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, dir->pattern, length);
    attributes = GetFileAttributesW(dir->pattern);
    if (attributes == INVALID_FILE_ATTRIBUTES) {
        directory_error(GetLastError()); free(dir->pattern); free(dir); return NULL;
    }
    if (!(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
        free(dir->pattern); free(dir); errno = ENOTDIR; return NULL;
    }
    --length;
    if (dir->pattern[length - 1] != L'/' && dir->pattern[length - 1] != L'\\')
        dir->pattern[length++] = L'\\';
    dir->pattern[length++] = L'*';
    dir->pattern[length] = 0;
    dir->handle = FindFirstFileW(dir->pattern, &dir->data);
    if (dir->handle == INVALID_HANDLE_VALUE) {
        directory_error(GetLastError()); free(dir->pattern); free(dir); return NULL;
    }
    dir->first = 1;
    return dir;
}

struct dirent *readdir(DIR *dir) {
    if (!dir) { errno = EBADF; return NULL; }
    if (dir->finished) { errno = 0; return NULL; }
    if (dir->first) dir->first = 0;
    else if (!FindNextFileW(dir->handle, &dir->data)) {
        DWORD error = GetLastError();
        dir->finished = 1;
        if (error == ERROR_NO_MORE_FILES) errno = 0;
        else directory_error(error);
        return NULL;
    }
    if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, dir->data.cFileName,
            -1, dir->entry.d_name, sizeof(dir->entry.d_name), NULL, NULL)) {
        errno = EILSEQ; return NULL;
    }
    dir->entry.d_ino = 0;
    dir->entry.d_type = (dir->data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? DT_DIR : DT_REG;
    return &dir->entry;
}

int closedir(DIR *dir) {
    if (!dir) { errno = EBADF; return -1; }
    if (dir->handle != INVALID_HANDLE_VALUE) FindClose(dir->handle);
    free(dir->pattern); free(dir);
    return 0;
}

void rewinddir(DIR *dir) {
    if (!dir) { errno = EBADF; return; }
    if (dir->handle != INVALID_HANDLE_VALUE) FindClose(dir->handle);
    dir->handle = FindFirstFileW(dir->pattern, &dir->data);
    dir->first = 1;
    dir->finished = dir->handle == INVALID_HANDLE_VALUE;
    if (dir->finished) directory_error(GetLastError());
}

void seekdir(DIR *dir, long position) {
    if (!dir || position < 0) { errno = EINVAL; return; }
    rewinddir(dir);
    while (position-- > 0 && readdir(dir)) {}
}
