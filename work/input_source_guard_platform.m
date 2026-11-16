#include "input_source_guard_platform.h"
#include <sandbox.h>

int HaoGouGuardApplySandbox(const char *profile) {
    char *error = 0;
    int result = sandbox_init(profile, 0, &error);
    if (error) sandbox_free_error(error);
    return result;
}

#include <libproc.h>
#include <unistd.h>
#include <sys/resource.h>

struct HaoGouGuardResources HaoGouGuardReadResources(void) {
    struct rusage_info_v2 usage = {0};
    struct rusage cpu = {0};
    if (getrusage(RUSAGE_SELF, &cpu) != 0 ||
        proc_pid_rusage(getpid(), RUSAGE_INFO_V2, (rusage_info_t *)&usage) != 0)
        return (struct HaoGouGuardResources){0};
    return (struct HaoGouGuardResources){
        .cpu_seconds = cpu.ru_utime.tv_sec + cpu.ru_utime.tv_usec / 1e6 +
                       cpu.ru_stime.tv_sec + cpu.ru_stime.tv_usec / 1e6,
        .phys_footprint = usage.ri_phys_footprint,
        .valid = 1
    };
}
