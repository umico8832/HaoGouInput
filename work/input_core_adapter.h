#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const HaoGouCoreErrorDomain;

typedef NS_ENUM(NSInteger, HaoGouCoreError) {
    HaoGouCoreWrongThread = 1,
    HaoGouCoreUnavailable,
    HaoGouCoreIncompatibleABI,
    HaoGouCoreInputRejected,
    HaoGouCoreCandidateOutOfRange,
    HaoGouCoreInvalidResult,
    HaoGouCorePersistenceFailed,
    HaoGouCoreCommitNotReady = 8,
};

// The native runtime owns composition and learning state. Use this facade in that
// process on the main thread, with a single owner of the current input session.
@interface HaoGouInputCore : NSObject
+ (nullable instancetype)attachWithError:(NSError * _Nullable * _Nullable)error;
- (instancetype)init NS_UNAVAILABLE;
- (BOOL)resetWithError:(NSError * _Nullable * _Nullable)error;
- (BOOL)appendInput:(NSString *)input error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteBackwardWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<NSString *> *)candidatesWithError:(NSError * _Nullable * _Nullable)error;
// CommitNotReady means no host commit was requested. Native composition may have
// advanced; query candidates and continue selecting without learning yet.
- (nullable NSString *)selectCandidateAtIndex:(NSUInteger)index error:(NSError * _Nullable * _Nullable)error;
- (BOOL)learnSelectionWithError:(NSError * _Nullable * _Nullable)error;
// Reports protected dictionary replacement failures. A successful return does
// not certify persistence paths for which the native engine exposes no result.
- (BOOL)saveLearningWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSDictionary<NSString *, NSString *> *)inputConfigurationWithError:(NSError * _Nullable * _Nullable)error;
- (BOOL)applyLocalSettings:(NSDictionary<NSString *,NSString *> *)changes error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
