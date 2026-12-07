#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const HaoGouDictionaryImportErrorDomain;
typedef NS_ERROR_ENUM(HaoGouDictionaryImportErrorDomain, HaoGouDictionaryImportError) {
    HaoGouDictionaryInvalidFile = 1,
    HaoGouDictionaryServiceUnavailable,
    HaoGouDictionaryBusy,
    HaoGouDictionaryStorageFailure,
    HaoGouDictionaryNativeFailure,
    HaoGouDictionaryResultUnknown,
    HaoGouDictionaryRollbackFailure,
};

/// 完成回调在主线程调用一次。成功时 error 为 nil；锁定版本的引擎不提供导入词数，addedCount 为 nil。
FOUNDATION_EXPORT void HaoGouImportChineseDictionary(NSURL *file,
    void (^completion)(NSNumber * _Nullable addedCount, NSError * _Nullable error));

NS_ASSUME_NONNULL_END
