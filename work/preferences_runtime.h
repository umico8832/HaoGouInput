// 设置兼容层向新设置界面桥接层公开的少量运行时入口（实现位于 preferences_customization.mm）。
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif
/// 当前原生设置控制器（SGPreferenceController），尚未加载时为 nil。
id _Nullable HaoGouPrefsController(void);
/// 新界面使用的统计视图（不含页面大标题）。
NSView *HaoGouPrefsStatisticsView(void);
CGFloat HaoGouPrefsStatisticsHeight(CGFloat width);
void HaoGouPrefsRefreshStatistics(void);
BOOL HaoGouPrefsDarkTheme(void);
BOOL HaoGouPrefsSetDarkTheme(BOOL dark);
void HaoGouPrefsOpenGuard(void (^completion)(NSString *_Nullable error));
void HaoGouPrefsOpenBackup(void (^completion)(NSString *_Nullable error));
NSString *HaoGouPrefsProfileRoot(void);
#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
