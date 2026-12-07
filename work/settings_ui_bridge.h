// 新设置界面（SwiftUI）与原生设置页之间的桥接接口。
// 新界面不直接写配置：每个设置项都对应一个隐藏的原生控件，修改时设置原生控件的值并发送它原来的 action，
// 由原生代码负责保存和通知输入进程。
#import <AppKit/AppKit.h>
#import "dictionary_import.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, HaoGouSettingKind) {
    HaoGouSettingKindToggle = 0,
    HaoGouSettingKindChoice = 1,
    HaoGouSettingKindAction = 2,
};

@interface HaoGouSettingState : NSObject
@property(copy) NSString *key;
@property HaoGouSettingKind kind;
/// 开关为 0/1，选项为当前序号（没有选中时为 -1）。
@property NSInteger value;
@property(copy) NSArray<NSString *> *options;
@property BOOL enabled;
/// 找到了对应的原生控件。找不到时界面显示为不可用，而不是崩溃。
@property BOOL available;
@end

@interface HaoGouApplicationRule : NSObject
@property(copy) NSString *key;
@property NSInteger scope;
@property BOOL supportsAll;
@property BOOL editable;
@end

@interface HaoGouApplicationRow : NSObject
@property(copy) NSString *identifier;
@property(copy) NSString *name;
@property(copy, nullable) NSString *path;
@property(copy) NSArray<NSNumber *> *checks;
@end

@interface HaoGouPhraseRow : NSObject
@property(copy) NSString *identifier;
@property(copy) NSString *abbreviation;
@property(copy) NSString *phrase;
@property(copy) NSString *position;
@end

NS_SWIFT_UI_ACTOR
@protocol HaoGouSettingsBackupWindow <NSObject>
- (BOOL)pauseForBackup;
- (void)resumeAfterBackup:(BOOL)restored NS_SWIFT_NAME(resumeAfterBackup(_:));
@end

@protocol HaoGouSettingsBackend <NSObject>
- (NSArray<HaoGouApplicationRule *> *)applicationRules;
- (NSArray<HaoGouApplicationRow *> *)applicationRows;
- (nullable NSString *)setApplicationScope:(NSInteger)scope column:(NSInteger)column;
- (nullable NSString *)setApplicationChecked:(BOOL)checked identifier:(NSString *)identifier column:(NSInteger)column;
- (nullable NSString *)removeApplication:(NSString *)identifier;
- (void)addApplicationURLs:(NSArray<NSURL *> *)urls;
- (void)leaveApplicationsPage;
- (NSArray<HaoGouPhraseRow *> *)phraseRows;
- (nullable NSString *)phraseLoadError;
- (nullable NSString *)validatePhrase:(HaoGouPhraseRow *)row;
- (nullable NSString *)validatePhrase:(HaoGouPhraseRow *)row column:(NSInteger)column;
- (nullable NSString *)savePhrase:(HaoGouPhraseRow *)row;
- (nullable NSString *)deletePhrases:(NSArray<NSString *> *)identifiers;
- (NSDictionary<NSString *, HaoGouSettingState *> *)settingStates;
- (void)setSettingValue:(NSInteger)value forKey:(NSString *)key;
- (void)performSettingAction:(NSString *)key;
/// 字数快照，键见 HaoGouPrefsStatisticsSnapshot，另含 saveFailed。
- (NSDictionary<NSString *, id> *)statisticsSnapshot;
/// 请求输入进程写出最新字数；写完或保存失败时发出 HaoGouSettingsStatisticsDidChangeNotification。
- (void)refreshStatistics;
- (void)openInputSourceGuard;
- (void)openBackup;
- (void)exportBackup;
- (void)importBackup;
@property(nonatomic, readonly, nullable) NSDate *lastBackupDate;
- (void)restoreAllDefaults;
- (void)revealDataFolder;
- (NSString *)displayName;
- (NSString *)versionDescription;
- (NSString *)engineVersion;
/// 最近一次操作失败的说明；成功后清空。
- (nullable NSString *)statusMessage;
@end

/// 原生控件状态可能变化时发出（任何设置修改、原生刷新、窗口重新激活）。
extern NSNotificationName const HaoGouSettingsStatesDidChangeNotification;
extern NSNotificationName const HaoGouSettingsStatisticsDidChangeNotification;


#ifdef __cplusplus
extern "C" {
#endif
id<HaoGouSettingsBackend> HaoGouSettingsBackendShared(void);
void HaoGouSettingsBackendNotifyChanged(void);
void HaoGouSettingsBackendReloadRestoredProfile(void);
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
