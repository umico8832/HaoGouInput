#import <Foundation/Foundation.h>

@class HaoGouInputCore;

NS_ASSUME_NONNULL_BEGIN

// Runs one deterministic learning phase against the caller's already-isolated
// HaoGouInputCore instance. The result contains only synthetic input metadata
// and ranks; it never returns dictionary contents or filesystem paths.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HaoGouProbeLearning(
    HaoGouInputCore *core, NSString *phase);

NS_ASSUME_NONNULL_END
