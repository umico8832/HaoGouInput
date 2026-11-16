int HaoGouGuardApplySandbox(const char *profile);
#include "data_access_lock.h"

#include <stdint.h>
struct HaoGouGuardResources {
    double cpu_seconds;
    uint64_t phys_footprint;
    int valid;
};
struct HaoGouGuardResources HaoGouGuardReadResources(void);
