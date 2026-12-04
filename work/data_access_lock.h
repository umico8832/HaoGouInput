#pragma once
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdlib.h>

// Keep the lock outside the profile: restoring swaps the whole profile directory.
static inline int HaoGouOpenNamedDataLock(const char *root, const char *name, int exclusive) {
    char canonical[PATH_MAX], path[PATH_MAX];
    struct stat info;
    if (!realpath(root, canonical) || strcmp(root, canonical) ||
        lstat(root, &info) || !S_ISDIR(info.st_mode) || info.st_uid != getuid()) return -1;
    if (strlcpy(path, root, sizeof(path)) >= sizeof(path) ||
        strlcat(path, name, sizeof(path)) >= sizeof(path)) return -1;
    int fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_uid != getuid() || info.st_nlink != 1 ||
        (info.st_mode & 0077) || flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB)) {
        close(fd); return -1;
    }
    return fd;
}

static inline int HaoGouOpenBackupOperationLock(const char *root, int exclusive) {
    return HaoGouOpenNamedDataLock(root, "/.haogou-backup.lock", exclusive);
}

static inline int HaoGouOpenDataLock(const char *root, int exclusive) {
    return HaoGouOpenNamedDataLock(root, "/.haogou-data.lock", exclusive);
}
