// 设置兼容层向新设置界面桥接层公开的少量运行时入口（实现位于 preferences_customization.mm）。
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif
/// 当前原生设置控制器（SGPreferenceController），尚未加载时为 nil。
id _Nullable HaoGouPrefsController(void);
/// 字数快照（today、total、daily，可能有 installedAt）；没有统计文件时为空字典。
NSDictionary *HaoGouPrefsStatisticsSnapshot(void);
/// 请求输入进程写出最新字数，写完后输入进程发出保存状态通知。
void HaoGouPrefsRequestStatistics(void);
void HaoGouPrefsOpenGuard(void (^completion)(NSString *_Nullable error));
typedef NS_ENUM(NSInteger, HaoGouBackupAction) {
    HaoGouBackupActionChoose,
    HaoGouBackupActionExport,
    HaoGouBackupActionImport,
};
BOOL HaoGouPrefsPauseForBackup(void);
void HaoGouPrefsResumeAfterBackup(void);
void HaoGouPrefsOpenBackup(HaoGouBackupAction action, void (^completion)(NSString *_Nullable error));
NSDate *_Nullable HaoGouPrefsLastBackupDate(void);
NSString *HaoGouPrefsProfileRoot(void);
#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
