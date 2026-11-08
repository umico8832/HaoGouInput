// 新设置界面的后端：把 SwiftUI 设置项映射到隐藏的原生设置控件。
// 读：直接读取原生控件的状态；写：设置原生控件后发送它原来的 action，保存与通知仍由原生代码完成。
#import "settings_ui_bridge.h"
#import "preferences_runtime.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <initializer_list>
#include <cstring>

NSNotificationName const HaoGouSettingsStatesDidChangeNotification=@"HaoGouSettingsStatesDidChange";

@implementation HaoGouSettingState
@end

namespace {
enum Owner { Common=1, KeyPress=2, Advance=3 };
struct Entry { const char *key; Owner owner; const char *ivar; };
// 映射表依据隔离会话中导出的原生控件清单（work/run_settings_inventory.py）。
// 未列入的原生控件（语音、表情、通讯录、Touch Bar、窗口模式等）不在新界面出现。
const Entry Entries[]={
    {"default.language",Common,"m_cnEnPop"},
    {"default.script",Common,"m_jianFanPop"},
    {"default.width",Common,"m_quanBanJiao"},
    {"menubar.statusIcon",Common,"m_statusItemBtn"},
    {"menubar.count",Common,"_inputStatIconButton"},
    {"menubar.total",Common,"_inputStatAllButton"},
    {"menubar.today",Common,"_inputStatTodayButton"},
    {"notice.style",Common,"_notiGrowTipButton"},
    {"desktop.bar",Common,"_m_statusBarButton"},
    {"desktop.opacity",Common,"_statusAlphaButton"},
    {"pinyin.mode",Common,"m_ctrPyMode"},
    {"pinyin.shuangpinScheme",Common,"m_ctrShuangPinSet"},
    {"pinyin.shuangpinWithQuanpin",Common,"m_ctrShuangPin_Use_QuanPin"},
    {"pinyin.superJianpin",Common,"m_superJianPin"},
    {"fuzzy.enabled",Advance,"m_useMoHuPYBtn"},
    {"fuzzy.manage",Advance,"m_moHuPYManagerBtn"},
    {"smart.context",Advance,"m_contextAwareBtn"},
    {"smart.frequency",Advance,"m_learnFrequencyBtn"},
    {"smart.composite",Advance,"m_compositeWordBtn"},
    {"smart.split",Advance,"m_splitInputBtn"},
    {"smart.vmode",Advance,"m_vModeBtn"},
    {"smart.tabFilter",Advance,"m_tableFilter"},
    {"smart.newWord",Advance,"m_learnNewWordBtn"},
    {"punct.smartNumber",Common,"_m_smartChangePucButton"},
    {"symbol.enabled",Common,"m_symbolSubBtn"},
    {"symbol.manage",Common,"m_symbolSubManagerBtn"},
    {"format.autoSpace",Common,"m_autoSpacesBtn"},
    {"key.language",KeyPress,"m_enCnSwitchButton"},
    {"key.script",KeyPress,"m_keyJianFanSwitchBtn"},
    {"key.width",KeyPress,"m_keyQuanBanSwitchButton"},
    {"key.punctuation",KeyPress,"m_keyTempCnEnSymbolBtn"},
    {"page.comma",KeyPress,"m_chkComma"},
    {"page.minus",KeyPress,"m_chkSub"},
    {"page.bracket",KeyPress,"m_chkLeftRight"},
    {"page.tab",KeyPress,"m_chkTab"},
    {"page.arrows",KeyPress,"m_chkDictorUpDown"},
    {"key.english",KeyPress,"m_keyEnglishInputSwitchBtn"},
    {"key.quickCandidate",KeyPress,"m_keyQuickCandiSwitchBtn"},
    {"keyboard.layout",KeyPress,"m_keyboardButton"},
    {"apps.englishPunctuation",Common,"m_cnUserCnSymbolButton"},
    {"apps.englishPunctuationList",Common,"m_cnUseEnSymbolAppsBtn"},
    {"apps.hideInline",Common,"m_hideInlineBtn"},
    {"apps.hideInlineList",Common,"m_hideInlineAppsBtn"},
    {"apps.autoEnglish",Advance,"m_autoEngMode"},
    {"apps.autoEnglishList",Advance,"m_autoEngSetBtn"},
    {"apps.browserEnglish",Common,"m_addressInBrowerBtn"},
    {"phrase.enabled",Advance,"m_useAbbrBtn"},
    {"phrase.builtin",Advance,"m_systemAbbrBtn"},
    {"phrase.manage",Advance,"m_abbrManagerBtn"},
    {"english.space",Advance,"m_insertSpaceInEIMBtn"},
};
const char *RestoreActions[]={"setAllDefaultValues:","setAllDefault_Values:","setAllDefaultValue:"};

id IvarValue(id object,const char *name) {
    if (!object) return nil;
    Ivar ivar=class_getInstanceVariable(object_getClass(object),name);
    if (!ivar) return nil;
    const char *type=ivar_getTypeEncoding(ivar);
    return type && type[0]=='@'?object_getIvar(object,ivar):nil;
}
id OwnerObject(Owner owner) {
    id controller=HaoGouPrefsController();
    return IvarValue(controller,owner==Common?"_commonViewViewController":owner==KeyPress?"m_controllerKeyPress":"m_controllerAdvance");
}
void PrepareNativePages(void) {
    static const char PreparedKey=0;
    for (Owner owner:{Common,KeyPress,Advance}) {
        id object=OwnerObject(owner);
        SEL reload=sel_registerName("reloadPreSet");
        if (!object || objc_getAssociatedObject(object,&PreparedKey) || ![object respondsToSelector:reload]) continue;
        // 原生切页才会读取配置并填充键盘菜单；SwiftUI 外壳不经过原工具栏。
        ((void(*)(id,SEL))objc_msgSend)(object,reload);
        objc_setAssociatedObject(object,&PreparedKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
NSControl *Control(const Entry &entry) {
    id value=IvarValue(OwnerObject(entry.owner),entry.ivar);
    return [value isKindOfClass:NSControl.class]?value:nil;
}
const Entry *Find(NSString *key) {
    for (const Entry &entry:Entries) if ([key isEqualToString:@(entry.key)]) return &entry;
    return nullptr;
}
// 弹出菜单的选项按显示顺序展开，子菜单（如“其他键盘”）里的条目也列出。
NSArray<NSMenuItem *> *MenuChoices(NSPopUpButton *popup) {
    NSMutableArray *items=[NSMutableArray array];
    for (NSMenuItem *item in popup.itemArray) {
        if (item.separatorItem || item.hidden) continue;
        if (item.hasSubmenu) { for (NSMenuItem *child in item.submenu.itemArray) if (!child.separatorItem && !child.hidden) [items addObject:child]; }
        else [items addObject:item];
    }
    return items;
}
// 打开原生二级设置窗口的按钮；其余按钮都是带状态的复选框。
BOOL IsActionKey(const char *key) {
    for (const char *name:{"pinyin.shuangpinScheme","fuzzy.manage","symbol.manage","apps.englishPunctuationList","apps.hideInlineList","apps.autoEnglishList","phrase.manage"})
        if (strcmp(name,key)==0) return YES;
    return NO;
}
NSView *NativePageRoot(Owner owner) {
    id controller=HaoGouPrefsController();
    if (owner==KeyPress) return IvarValue(controller,"m_viewkeyPress");
    if (owner==Advance) return IvarValue(controller,"m_viewadvance");
    id common=IvarValue(controller,"_commonViewViewController");
    return [common isViewLoaded]?[common view]:nil;
}
NSControl *ControlWithAction(NSView *root,SEL action) {
    for (NSView *view in root.subviews) {
        if ([view isKindOfClass:NSControl.class] && [(NSControl *)view action]==action) return (NSControl *)view;
        NSControl *nested=ControlWithAction(view,action);
        if (nested) return nested;
    }
    return nil;
}
}

@interface HaoGouSettingsBridgeBackend : NSObject<HaoGouSettingsBackend>
@property(copy,nullable) NSString *message;
+ (instancetype)shared;
- (void)notifyChanged;
@end

@implementation HaoGouSettingsBridgeBackend
+ (instancetype)shared {
    static HaoGouSettingsBridgeBackend *backend;
    static dispatch_once_t once;
    dispatch_once(&once,^{backend=[HaoGouSettingsBridgeBackend new];});
    return backend;
}
- (void)notifyChanged {
    dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:HaoGouSettingsStatesDidChangeNotification object:self];
    });
}
- (NSDictionary<NSString *,HaoGouSettingState *> *)settingStates {
    PrepareNativePages();
    NSMutableDictionary *states=[NSMutableDictionary dictionary];
    for (const Entry &entry:Entries) {
        HaoGouSettingState *state=[HaoGouSettingState new];
        state.key=@(entry.key);state.options=@[];state.value=-1;
        NSControl *control=Control(entry);
        state.available=control!=nil;
        state.enabled=control.enabled;
        if ([control isKindOfClass:NSPopUpButton.class]) {
            NSPopUpButton *popup=(NSPopUpButton *)control;
            NSArray<NSMenuItem *> *items=MenuChoices(popup);
            NSMutableArray *titles=[NSMutableArray array];
            for (NSMenuItem *item in items) [titles addObject:item.title ?: @""];
            state.kind=HaoGouSettingKindChoice;state.options=titles;
            NSUInteger index=popup.selectedItem?[items indexOfObjectIdenticalTo:popup.selectedItem]:NSNotFound;
            if (index==NSNotFound && popup.titleOfSelectedItem) index=[titles indexOfObject:popup.titleOfSelectedItem];
            state.value=index==NSNotFound?-1:(NSInteger)index;
        } else if ([control isKindOfClass:NSMatrix.class]) {
            NSMatrix *matrix=(NSMatrix *)control;
            NSMutableArray *titles=[NSMutableArray array];
            for (NSCell *cell in matrix.cells) [titles addObject:cell.title ?: @""];
            state.kind=HaoGouSettingKindChoice;state.options=titles;
            NSUInteger index=matrix.selectedCell?[matrix.cells indexOfObjectIdenticalTo:matrix.selectedCell]:NSNotFound;
            state.value=index==NSNotFound?-1:(NSInteger)index;
        } else if ([control isKindOfClass:NSButton.class]) {
            NSButton *button=(NSButton *)control;
            BOOL action=IsActionKey(entry.key);
            state.kind=action?HaoGouSettingKindAction:HaoGouSettingKindToggle;
            state.value=action?0:(button.state==NSControlStateValueOn);
        }
        states[state.key]=state;
    }
    return states;
}
- (void)setSettingValue:(NSInteger)value forKey:(NSString *)key {
    PrepareNativePages();
    const Entry *entry=Find(key);
    NSControl *control=entry?Control(*entry):nil;
    if (!control || !control.enabled) { [self notifyChanged];return; }
    if ([control isKindOfClass:NSPopUpButton.class]) {
        NSPopUpButton *popup=(NSPopUpButton *)control;
        NSArray<NSMenuItem *> *items=MenuChoices(popup);
        if (value<0 || value>=(NSInteger)items.count) { [self notifyChanged];return; }
        NSMenuItem *item=items[value];
        if (item.menu==popup.menu) [popup selectItem:item];
        SEL generic=sel_registerName("_popUpItemAction:");
        if (item.action && item.action!=generic) [NSApp sendAction:item.action to:item.target from:item];
        else if (popup.action) [popup sendAction:popup.action to:popup.target];
    } else if ([control isKindOfClass:NSMatrix.class]) {
        NSMatrix *matrix=(NSMatrix *)control;
        if (value<0 || value>=(NSInteger)matrix.cells.count) { [self notifyChanged];return; }
        NSInteger row=0,column=0;
        if ([matrix getRow:&row column:&column ofCell:matrix.cells[value]]) [matrix selectCellAtRow:row column:column];
        [matrix sendAction:matrix.action to:matrix.target];
    } else if ([control isKindOfClass:NSButton.class]) {
        NSButton *button=(NSButton *)control;
        if (value && ([key isEqual:@"menubar.total"] || [key isEqual:@"menubar.today"])) {
            NSButton *peer=(NSButton *)Control(*Find([key isEqual:@"menubar.total"]?@"menubar.today":@"menubar.total"));
            // 原 action 只改 sender 对应的位，不会清掉另一个字数来源。
            if (peer.state==NSControlStateValueOn) {
                peer.state=NSControlStateValueOff;
                [peer sendAction:peer.action to:peer.target];
            }
        }
        button.state=value?NSControlStateValueOn:NSControlStateValueOff;
        [button sendAction:button.action to:button.target];
    }
    [self notifyChanged];
}
- (void)performSettingAction:(NSString *)key {
    PrepareNativePages();
    const Entry *entry=Find(key);
    NSControl *control=entry?Control(*entry):nil;
    if (control.enabled && control.action) {
        NSWindow *host=nil;
        for (NSWindow *window in NSApp.windows) if ([window.identifier isEqual:@"HaoGouSettingsUI"]) { host=window;break; }
        NSView *root=entry?NativePageRoot(entry->owner):nil;
        NSView *parent=root.superview;
        NSUInteger index=parent?[parent.subviews indexOfObjectIdenticalTo:root]:NSNotFound;
        NSRect frame=root.frame;BOOL hidden=root.hidden;
        // 二级 action 从原页面或 sender.window 找 sheet 父窗口。
        if (host && root) { root.hidden=YES;[host.contentView addSubview:root]; }
        @try { [control sendAction:control.action to:control.target]; }
        @finally {
            if (host && root) {
                [root removeFromSuperview];
                if (parent) {
                    NSView *next=index<parent.subviews.count?parent.subviews[index]:nil;
                    [parent addSubview:root positioned:next?NSWindowBelow:NSWindowAbove relativeTo:next];
                }
                root.frame=frame;root.hidden=hidden;
            }
        }
    }
    [self notifyChanged];
}
- (NSInteger)themeIndex { return HaoGouPrefsDarkTheme()?1:0; }
- (BOOL)setThemeIndex:(NSInteger)index {
    BOOL saved=HaoGouPrefsSetDarkTheme(index==1);
    self.message=saved?nil:@"主题未保存";
    [self notifyChanged];
    return saved;
}
- (NSView *)statisticsView { return HaoGouPrefsStatisticsView(); }
- (CGFloat)statisticsHeightForWidth:(CGFloat)width { return HaoGouPrefsStatisticsHeight(width); }
- (void)refreshStatistics { HaoGouPrefsRefreshStatistics(); }
- (void)openInputSourceGuard {
    self.message=nil;
    HaoGouPrefsOpenGuard(^(NSString *error){ self.message=error;[self notifyChanged]; });
}
- (void)openBackup {
    self.message=nil;
    HaoGouPrefsOpenBackup(^(NSString *error){ self.message=error;[self notifyChanged]; });
}
- (void)restoreAllDefaults {
    for (int owner=Common;owner<=Advance;owner++) {
        NSControl *button=ControlWithAction(NativePageRoot((Owner)owner),sel_registerName(RestoreActions[owner-1]));
        if (button.action) [button sendAction:button.action to:button.target];
    }
    [self notifyChanged];
}
- (void)revealDataFolder {
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:HaoGouPrefsProfileRoot()]]];
}
- (NSString *)displayName { return HAOGOU_DISPLAY_NAME; }
- (NSString *)versionDescription {
    NSDictionary *info=NSBundle.mainBundle.infoDictionary;
    NSString *version=info[@"HaoGouProjectVersion"] ?: @"—";
    NSString *build=info[@"HaoGouProjectBuild"];
    return build?[NSString stringWithFormat:@"%@（%@）",version,build]:version;
}
// 设置程序自己的 CFBundleVersion 是 1，引擎版本取 CFBundleShortVersionString（与宿主一致的 6.25.1.x）。
- (NSString *)engineVersion { return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"—"; }
- (NSString *)statusMessage { return self.message; }
@end

extern "C" id<HaoGouSettingsBackend> HaoGouSettingsBackendShared(void) { return [HaoGouSettingsBridgeBackend shared]; }
extern "C" void HaoGouSettingsBackendNotifyChanged(void) { [[HaoGouSettingsBridgeBackend shared] notifyChanged]; }
