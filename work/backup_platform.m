#include "backup_platform.h"
#include <stdio.h>
#include <sandbox.h>

int HaoGouBackupSandbox(const char *profile) {
    char *error = NULL;
    int result = sandbox_init(profile, 0, &error);
    if (error) sandbox_free_error(error);
    return result;
}

int HaoGouBackupSwap(const char *first, const char *second) {
    return renamex_np(first, second, RENAME_SWAP);
}
