/* UTF-8 directory adapter for the Windows GNU Make build.
   Use Win32 wide APIs instead of legacy CRT multibyte enumeration. */
#ifndef THEOSMAKE_DIRENT_H
#define THEOSMAKE_DIRENT_H
#include <windows.h>
#include <sys/types.h>
#define DT_UNKNOWN 0
#define DT_DIR 4
#define DT_REG 8
struct dirent {
    ino_t d_ino;
    unsigned char d_type;
    char d_name[1024]; /* A 255 UTF-16-unit filename can exceed 260 UTF-8 bytes. */
};
typedef struct theosmake_dir DIR;
DIR *opendir(const char *path);
struct dirent *readdir(DIR *dir);
int closedir(DIR *dir);
void rewinddir(DIR *dir);
void seekdir(DIR *dir, long position);
#endif
