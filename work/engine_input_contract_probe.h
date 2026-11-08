#import <Foundation/Foundation.h>

@class HaoGouInputCore;

NS_ASSUME_NONNULL_BEGIN

// The caller owns the isolated engine process and invokes this after native
// initialization has returned on its main thread.  The probe sends no system
// events and does not persist learning data.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HaoGouProbeInputContract(HaoGouInputCore *core);

NS_ASSUME_NONNULL_END
