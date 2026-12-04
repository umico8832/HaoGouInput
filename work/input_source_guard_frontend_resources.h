#include "input_source_guard_platform.h"
#include <stdint.h>
struct HaoGouGuardResources {
    double cpu_seconds;
    uint64_t phys_footprint;
    int valid;
};

#include <libproc.h>
#include <unistd.h>
#include <sys/resource.h>

static inline struct HaoGouGuardResources HaoGouGuardReadResources(void) {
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
