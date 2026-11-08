#import <Foundation/Foundation.h>
#ifdef HAOGOU_SAVE_GUARD_TEST
#include <sys/types.h>
#endif

NS_ASSUME_NONNULL_BEGIN

// Starts one thread-local observation scope for a native user-dictionary save.
// A zero result from TakeFailure means this guard did not observe a protected
// copy failure; it does not certify every native persistence path.
FOUNDATION_EXPORT void HaoGouSaveGuardBegin(void);
FOUNDATION_EXPORT int HaoGouSaveGuardTakeFailure(void);

#ifdef HAOGOU_SAVE_GUARD_TEST
typedef struct {
    int (*copyData)(int source, int destination);
    int (*syncFile)(int descriptor);
    int (*replaceFile)(int sourceDirectory, const char *source, int destinationDirectory, const char *destination);
} HaoGouSaveGuardTestIO;

// Test-only entry point. It accepts only a caller-created synthetic profile.
FOUNDATION_EXPORT int HaoGouSaveGuardTestAtomicReplace(const char *source,
                                                        const char *destination,
                                                        const char *profile,
                                                        const HaoGouSaveGuardTestIO *io);
FOUNDATION_EXPORT unsigned HaoGouSaveGuardTestTakeHitCount(void);
FOUNDATION_EXPORT int HaoGouSaveGuardTestPassThroughCopy(const char *source, const char *destination);
#endif

NS_ASSUME_NONNULL_END
