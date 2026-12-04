#include "input_source_guard_platform.h"
#include <sandbox.h>

int HaoGouGuardApplySandbox(const char *profile) {
    char *error = 0;
    int result = sandbox_init(profile, 0, &error);
    if (error) sandbox_free_error(error);
    return result;
}
