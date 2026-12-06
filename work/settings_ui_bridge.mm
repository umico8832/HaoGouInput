// 新设置界面的后端：把 SwiftUI 设置项映射到隐藏的原生设置控件。
// 读：直接读取原生控件的状态；写：设置原生控件后发送它原来的 action，保存与通知仍由原生代码完成。
#import "settings_ui_bridge.h"
#import "preferences_runtime.h"
#import <Carbon/Carbon.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <initializer_list>
#include <cstring>

NSNotificationName const HaoGouSettingsStatesDidChangeNotification=@"HaoGouSettingsStatesDidChange";
NSNotificationName const HaoGouSettingsStatisticsDidChangeNotification=@"HaoGouSettingsStatisticsDidChange";

@implementation HaoGouSettingState
@end
@implementation HaoGouApplicationRule
@end
@implementation HaoGouApplicationRow
@end
@implementation HaoGouPhraseRow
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
    {"menubar.countIcon",Common,"_inputStatIconButton"},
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
void PrepareNativePages(BOOL force=NO) {
    static const char PreparedKey=0;
    for (Owner owner:{Common,KeyPress,Advance}) {
        id object=OwnerObject(owner);
        SEL reload=sel_registerName("reloadPreSet");
        if (!object || (!force && objc_getAssociatedObject(object,&PreparedKey)) || ![object respondsToSelector:reload]) continue;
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
    BOOL keyboard=popup==IvarValue(OwnerObject(KeyPress),"m_keyboardButton");
    NSMutableSet *submenuTitles=[NSMutableSet set];
    if (keyboard) for (NSMenuItem *parent in popup.itemArray)
        for (NSMenuItem *child in parent.submenu.itemArray)
            if (!child.separatorItem && !child.hidden) [submenuTitles addObject:child.title];
    for (NSMenuItem *item in popup.itemArray) {
        if (item.separatorItem || item.hidden) continue;
        if (item.hasSubmenu) { for (NSMenuItem *child in item.submenu.itemArray) if (!child.separatorItem && !child.hidden) [items addObject:child]; }
        // 原生把最近选中的其他布局复制到顶层；展开后保留子菜单里的固定位置。
        else if (!keyboard || ![submenuTitles containsObject:item.title]) [items addObject:item];
    }
    NSMenuItem *selected=popup.selectedItem;
    if (keyboard && selected && !selected.separatorItem && !selected.hasSubmenu &&
        ![items containsObject:selected] && ![[items valueForKey:@"title"] containsObject:selected.title]) [items addObject:selected];
    return items;
}
NSArray<NSMenuItem *> *FilterKeyboardChoices(NSArray<NSMenuItem *> *items,NSString *selectedTitle,NSSet<NSString *> *enabledTitles) {
    NSMutableArray<NSMenuItem *> *filtered=[NSMutableArray array];
    BOOL matched=NO;
    for (NSMenuItem *item in items) {
        BOOL enabled=[enabledTitles containsObject:item.title];
        matched|=enabled;
        if (enabled || [item.title isEqualToString:selectedTitle]) [filtered addObject:item];
    }
    return matched?filtered:items;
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
// 原生二进制接口依据符号与反汇编核对；类型 3/2/0 分别是英文标点、隐藏行内、自动英文。
const NSInteger ApplicationTypes[]={3,2,0};
const char *ApplicationKeys[]={"apps.englishPunctuation","apps.hideInline","apps.autoEnglish"};
id SendObject(id object,const char *selector) { return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(selector)); }
void SendVoid(id object,const char *selector) { ((void(*)(id,SEL))objc_msgSend)(object,sel_registerName(selector)); }
NSWindow *SettingsHost(void) {
    for (NSWindow *window in NSApp.windows) if ([window.identifier isEqual:@"HaoGouSettingsUI"]) return window;
    return nil;
}
id ApplicationList(NSInteger column) {
    if (column<0 || column>2) return nil;
    id owner=OwnerObject(column==2?Advance:Common);
    if (![owner respondsToSelector:sel_registerName("appWindowController")]) return nil;
    id list=SendObject(owner,"appWindowController");
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(list,sel_registerName("loadDataByType:"),ApplicationTypes[column]);
    return [IvarValue(list,"m_appsUserSetArray") isKindOfClass:NSMutableArray.class]?list:nil;
}
static thread_local __unsafe_unretained id ObservedApplicationArray;
static thread_local BOOL ApplicationWriteSucceeded;
static NSMutableDictionary<NSString *,NSValue *> *ArrayWriteImplementations;
BOOL ObserveApplicationWrite(id array,SEL selector,NSString *path,BOOL atomic) {
    Class cls=object_getClass(array);
    IMP original=nullptr;
    for (Class current=cls;current && !original;current=class_getSuperclass(current))
        original=(IMP)[ArrayWriteImplementations[NSStringFromClass(current)] pointerValue];
    BOOL result=((BOOL(*)(id,SEL,id,BOOL))original)(array,selector,path,atomic);
    if (array==ObservedApplicationArray) ApplicationWriteSucceeded=result;
    return result;
}
BOOL SaveApplicationList(id list) {
    id array=IvarValue(list,"m_appsUserSetArray");
    // 原生保存不建目录；从没用过名单窗口的数据目录里还没有这一层，先在本账户数据目录内补建。
    NSString *directory=[IvarValue(list,"m_appsUserSetPath") stringByDeletingLastPathComponent];
    NSString *root=[[HaoGouPrefsProfileRoot() stringByDeletingLastPathComponent] stringByAppendingString:@"/"];
    if ([directory hasPrefix:root] && ![NSFileManager.defaultManager fileExistsAtPath:directory])
        [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    SEL selector=@selector(writeToFile:atomically:);
    Class cls=object_getClass(array);
    if (!ArrayWriteImplementations) ArrayWriteImplementations=[NSMutableDictionary dictionary];
    if (!ArrayWriteImplementations[NSStringFromClass(cls)]) {
        Method method=class_getInstanceMethod(cls,selector);
        IMP original=method_getImplementation(method);
        if (original!=(IMP)ObserveApplicationWrite) {
            ArrayWriteImplementations[NSStringFromClass(cls)]=[NSValue valueWithPointer:(const void *)original];
            if (!class_addMethod(cls,selector,(IMP)ObserveApplicationWrite,method_getTypeEncoding(method)))
                method_setImplementation(class_getInstanceMethod(cls,selector),(IMP)ObserveApplicationWrite);
        }
    }
    ObservedApplicationArray=array;ApplicationWriteSucceeded=NO;
    @try { SendVoid(list,"saveSetToPlist"); }
    @finally { ObservedApplicationArray=nil; }
    return ApplicationWriteSucceeded;
}
id PhraseManager(void) {
    PrepareNativePages();
    id manager=IvarValue(OwnerObject(Advance),"m_abbrManager");
    if ([manager respondsToSelector:sel_registerName("loadAbbrLocalData")]) SendVoid(manager,"loadAbbrLocalData");
    return manager;
}
const char PhraseRowIdentityKey=0;
NSString *PhraseIdentity(id row) {
    NSString *identifier=objc_getAssociatedObject(row,&PhraseRowIdentityKey);
    if (!identifier) {
        identifier=NSUUID.UUID.UUIDString;
        objc_setAssociatedObject(row,&PhraseRowIdentityKey,identifier,OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    return identifier;
}
BOOL SavePhrases(id manager) {
    SendVoid(manager,"saveAbbrSetToFile");
    return ((BOOL(*)(id,SEL))objc_msgSend)(manager,sel_registerName("haogouPhraseSaveSucceeded"));
}
void RebuildPhraseDisplay(id manager) {
    [IvarValue(manager,"m_abbrSetArray") removeAllObjects];
    [IvarValue(manager,"m_abbrDictSort") removeAllObjects];
    for (NSDictionary *row in IvarValue(manager,"m_abbrSetArrayAll"))
        if (![row[@"type"] isEqual:@"del"]) ((void(*)(id,SEL,id))objc_msgSend)(manager,sel_registerName("addShowAbbrSetArray:"),row);
    [IvarValue(manager,"m_abbrSetTableView") reloadData];
}

}

@interface HaoGouSettingsBridgeBackend : NSObject<HaoGouSettingsBackend>
@property(copy,nullable) NSString *message;
@property NSMutableDictionary<NSString *,HaoGouApplicationRow *> *transientApplications;
@property BOOL statisticsSaveFailed;
@property(copy,nullable) NSString *phraseLoadingError;
@property(copy,nullable) NSArray<NSString *> *keyboardOptions;
+ (instancetype)shared;
- (void)notifyChanged;
- (NSSet<NSString *> *)enabledKeyboardLayoutTitles;
@end

@implementation HaoGouSettingsBridgeBackend
+ (instancetype)shared {
    static HaoGouSettingsBridgeBackend *backend;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        backend=[HaoGouSettingsBridgeBackend new];
        __weak HaoGouSettingsBridgeBackend *weakBackend=backend;
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".statisticsSaveStatus"] object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            weakBackend.statisticsSaveFailed=![note.userInfo[@"saved"] boolValue];
            [NSNotificationCenter.defaultCenter postNotificationName:HaoGouSettingsStatisticsDidChangeNotification object:weakBackend];
        }];
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:(__bridge NSString *)kTISNotifyEnabledKeyboardInputSourcesChanged
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *){ [weakBackend notifyChanged]; }];
    });
    return backend;
}
- (void)notifyChanged {
    dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:HaoGouSettingsStatesDidChangeNotification object:self];
    });
}
- (NSSet<NSString *> *)enabledKeyboardLayoutTitles {
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceType:(__bridge NSString *)kTISTypeKeyboardLayout};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,false);
    NSMutableSet<NSString *> *titles=[NSMutableSet set];
    // 原生 changeKeyBoard 按 TIS 的本地化名称找 source ID，菜单项本身不保存 ID。
    for (CFIndex i=0;sources && i<CFArrayGetCount(sources);i++) {
        auto source=(TISInputSourceRef)CFArrayGetValueAtIndex(sources,i);
        NSString *title=(__bridge NSString *)TISGetInputSourceProperty(source,kTISPropertyLocalizedName);
        if (title.length) [titles addObject:title];
    }
    if (sources) CFRelease(sources);
    return titles;
}
- (NSDictionary<NSString *,HaoGouSettingState *> *)settingStates {
    PrepareNativePages();
    NSMutableDictionary<NSString *,HaoGouSettingState *> *states=[NSMutableDictionary dictionary];
    for (const Entry &entry:Entries) {
        HaoGouSettingState *state=[HaoGouSettingState new];
        state.key=@(entry.key);state.options=@[];state.value=-1;
        NSControl *control=Control(entry);
        state.available=control!=nil;
        state.enabled=control.enabled;
        if ([control isKindOfClass:NSPopUpButton.class]) {
            NSPopUpButton *popup=(NSPopUpButton *)control;
            NSArray<NSMenuItem *> *items=MenuChoices(popup);
            BOOL keyboard=[state.key isEqualToString:@"keyboard.layout"];
            if (keyboard) items=FilterKeyboardChoices(items,popup.titleOfSelectedItem,[self enabledKeyboardLayoutTitles]);
            NSMutableArray *titles=[NSMutableArray array];
            for (NSMenuItem *item in items) [titles addObject:item.title ?: @""];
            state.kind=HaoGouSettingKindChoice;state.options=titles;
            if (keyboard) self.keyboardOptions=state.options;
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
    HaoGouSettingState *count=[HaoGouSettingState new];
    count.key=@"menubar.count";count.kind=HaoGouSettingKindToggle;count.options=@[];
    count.available=states[@"menubar.total"].available && states[@"menubar.today"].available;
    count.enabled=states[@"menubar.total"].enabled && states[@"menubar.today"].enabled;
    count.value=states[@"menubar.total"].value==1 || states[@"menubar.today"].value==1;
    states[count.key]=count;
    return states;
}
- (void)setSettingValue:(NSInteger)value forKey:(NSString *)key {
    PrepareNativePages();
    if ([key isEqual:@"menubar.count"]) {
        NSDictionary<NSString *,HaoGouSettingState *> *states=[self settingStates];
        if (!states[key].enabled) { [self notifyChanged];return; }
        NSString *selected=states[@"menubar.total"].value==1?@"menubar.total":states[@"menubar.today"].value==1?@"menubar.today":nil;
        if (selected) [NSUserDefaults.standardUserDefaults setObject:selected forKey:@"HaoGouMenuCounterSource"];
        if (value) {
            NSString *source=[NSUserDefaults.standardUserDefaults stringForKey:@"HaoGouMenuCounterSource"];
            [self setSettingValue:1 forKey:[source isEqual:@"menubar.today"]?source:@"menubar.total"];
        } else {
            [self setSettingValue:0 forKey:@"menubar.total"];
            [self setSettingValue:0 forKey:@"menubar.today"];
        }
        return;
    }
    const Entry *entry=Find(key);
    NSControl *control=entry?Control(*entry):nil;
    if (!control || !control.enabled) { [self notifyChanged];return; }
    if ([control isKindOfClass:NSPopUpButton.class]) {
        NSPopUpButton *popup=(NSPopUpButton *)control;
        NSArray<NSMenuItem *> *items=MenuChoices(popup);
        NSInteger index=value;
        if ([key isEqualToString:@"keyboard.layout"]) {
            // 序号对应刚交给界面的标题；系统布局或原生菜单重载后，仍按这个标题选择。
            NSArray<NSString *> *titles=self.keyboardOptions ?: [self settingStates][key].options;
            if (value<0 || value>=(NSInteger)titles.count) { [self notifyChanged];return; }
            index=[[items valueForKey:@"title"] indexOfObject:titles[value]];
        }
        if (index<0 || index>=(NSInteger)items.count) { [self notifyChanged];return; }
        NSMenuItem *item=items[index];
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
            [NSUserDefaults.standardUserDefaults setObject:key forKey:@"HaoGouMenuCounterSource"];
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
- (NSArray<HaoGouApplicationRule *> *)applicationRules {
    PrepareNativePages();
    NSMutableArray *result=[NSMutableArray array];
    for (NSInteger column=0;column<3;column++) {
        id list=ApplicationList(column);
        HaoGouApplicationRule *rule=[HaoGouApplicationRule new];rule.key=@(ApplicationKeys[column]);
        NSButton *all=IvarValue(list,"m_enableInAllAppsBtn");
        rule.supportsAll=column==0 && all!=nil;
        rule.editable=list!=nil && [list respondsToSelector:sel_registerName("saveSetToPlist")];
        rule.scope=((NSButton *)Control(*Find(rule.key))).state==NSControlStateValueOn?(rule.supportsAll && all.state==NSControlStateValueOn?1:2):0;
        [result addObject:rule];
    }
    return result;
}
- (NSArray<HaoGouApplicationRow *> *)applicationRows {
    if (!self.transientApplications) self.transientApplications=[NSMutableDictionary dictionary];
    NSMutableDictionary *rows=[NSMutableDictionary dictionary];
    for (NSString *identifier in self.transientApplications) {
        HaoGouApplicationRow *row=self.transientApplications[identifier];row.checks=@[@NO,@NO,@NO];rows[identifier]=row;
    }
    for (NSInteger column=0;column<3;column++) {
        id list=ApplicationList(column);
        for (NSDictionary *native in IvarValue(list,"m_appsUserSetArray")) {
            NSString *identifier=native[@"identifier"];
            if (!identifier.length || ![native[@"isCheck"] boolValue]) continue;
            HaoGouApplicationRow *row=rows[identifier];
            if (!row) {
                row=[HaoGouApplicationRow new];row.identifier=identifier;row.checks=@[@NO,@NO,@NO];rows[identifier]=row;
            }
            NSURL *url=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier];
            row.path=url.path;row.name=url?[[NSFileManager.defaultManager displayNameAtPath:url.path] stringByDeletingPathExtension]:identifier;
            NSMutableArray *checks=[row.checks mutableCopy];checks[column]=@YES;row.checks=checks;
        }
    }
    return [[rows allValues] sortedArrayUsingComparator:^NSComparisonResult(HaoGouApplicationRow *a,HaoGouApplicationRow *b){
        NSComparisonResult order=[a.name localizedCaseInsensitiveCompare:b.name];return order==NSOrderedSame?[a.identifier compare:b.identifier]:order;
    }];
}
- (NSString *)setApplicationScope:(NSInteger)scope column:(NSInteger)column {
    NSArray *rules=[self applicationRules];
    if (column<0 || column>=3 || scope<0 || scope>2 || (scope==1 && ![rules[column] supportsAll])) return @"无法设置此规则范围";
    id list=ApplicationList(column);
    if (![rules[column] editable]) return @"请在原生名单窗口中修改此规则";
    if ([rules[column] supportsAll]) {
        NSButton *all=IvarValue(list,"m_enableInAllAppsBtn");all.state=scope==1?NSControlStateValueOn:NSControlStateValueOff;
        ((void(*)(id,SEL,id))objc_msgSend)(list,sel_registerName("setEnableInAllApps:"),all);
    }
    [self setSettingValue:scope==0?0:1 forKey:@(ApplicationKeys[column])];
    return nil;
}
- (NSString *)setApplicationChecked:(BOOL)checked identifier:(NSString *)identifier column:(NSInteger)column {
    NSArray *rules=[self applicationRules];
    if (column<0 || column>=3 || ![rules[column] editable] || [rules[column] scope]!=2) return @"此规则当前不按应用调整";
    id list=ApplicationList(column);NSMutableArray *array=IvarValue(list,"m_appsUserSetArray");
    NSArray *before=[[NSArray alloc] initWithArray:array copyItems:YES];
    HaoGouApplicationRow *display=nil;
    for (HaoGouApplicationRow *row in [self applicationRows]) if ([row.identifier isEqual:identifier]) {display=row;break;}
    if (!display) return @"请先添加应用";
    self.transientApplications[identifier]=display;
    // applicationRows 会切换同一个原生名单对象的类型，写入前重新载入目标名单。
    list=ApplicationList(column);array=IvarValue(list,"m_appsUserSetArray");
    NSIndexSet *matches=[array indexesOfObjectsPassingTest:^BOOL(NSDictionary *row,NSUInteger index,BOOL *stop){return [row[@"identifier"] isEqual:identifier];}];
    [array removeObjectsAtIndexes:matches];
    if (checked) [array addObject:[@{@"identifier":identifier,@"name":display.name,@"iconPath":@"",@"isCheck":@"1",@"from":@"user"} mutableCopy]];
    if (!SaveApplicationList(list)) { [array setArray:before];return @"应用规则未保存，已恢复刚才的勾选"; }
    [self notifyChanged];return nil;
}
- (NSString *)removeApplication:(NSString *)identifier {
    NSMutableArray *snapshots=[NSMutableArray array];
    for (NSInteger column=0;column<3;column++) {
        id list=ApplicationList(column);
        if (!list) return @"部分名单需要在原生窗口中移除应用";
        [snapshots addObject:[[NSArray alloc] initWithArray:IvarValue(list,"m_appsUserSetArray") copyItems:YES]];
    }
    for (NSInteger column=0;column<3;column++) {
        id list=ApplicationList(column);NSMutableArray *array=IvarValue(list,"m_appsUserSetArray");
        NSIndexSet *matches=[array indexesOfObjectsPassingTest:^BOOL(NSDictionary *row,NSUInteger index,BOOL *stop){return [row[@"identifier"] isEqual:identifier];}];
        if (!matches.count) continue;
        [array removeObjectsAtIndexes:matches];
        if (!SaveApplicationList(list)) {
            [array setArray:snapshots[column]];
            BOOL rolledBack=YES;
            for (NSInteger previous=0;previous<column;previous++) {
                id earlier=ApplicationList(previous);[IvarValue(earlier,"m_appsUserSetArray") setArray:snapshots[previous]];
                rolledBack=SaveApplicationList(earlier) && rolledBack;
            }
            return rolledBack?@"应用未移除，名单已恢复":@"部分名单未能恢复，请重试移除应用";
        }
    }
    [self.transientApplications removeObjectForKey:identifier];[self notifyChanged];return nil;
}
- (void)addApplicationURLs:(NSArray<NSURL *> *)urls {
    if (!self.transientApplications) self.transientApplications=[NSMutableDictionary dictionary];
    for (NSURL *url in urls) {
        NSBundle *bundle=[NSBundle bundleWithURL:url];NSString *identifier=bundle.bundleIdentifier;
        if (!identifier.length) continue;
        HaoGouApplicationRow *row=[HaoGouApplicationRow new];row.identifier=identifier;row.path=url.path;
        row.name=[[NSFileManager.defaultManager displayNameAtPath:url.path] stringByDeletingPathExtension];row.checks=@[@NO,@NO,@NO];
        self.transientApplications[identifier]=row;
    }
    [self notifyChanged];
}
- (void)leaveApplicationsPage { [self.transientApplications removeAllObjects]; }
- (NSArray<HaoGouPhraseRow *> *)phraseRows {
    id manager=PhraseManager();
    if (!manager || !((BOOL(*)(id,SEL))objc_msgSend)(manager,sel_registerName("haogouPhraseLoadSucceeded"))) {
        self.phraseLoadingError=@"自定义短语暂未加载，请重新打开此页重试";
        return @[];
    }
    self.phraseLoadingError=nil;
    NSMutableArray *result=[NSMutableArray array];
    for (NSDictionary *native in IvarValue(manager,"m_abbrSetArrayAll")) {
        if ([native[@"type"] isEqual:@"del"]) continue;
        HaoGouPhraseRow *row=[HaoGouPhraseRow new];row.identifier=PhraseIdentity(native);
        row.abbreviation=native[@"abbrPy"] ?: @"";row.phrase=native[@"abbrPhrase"] ?: @"";row.position=[native[@"pos"] description] ?: @"1";
        [result addObject:row];
    }
    return result;
}
- (NSString *)phraseLoadError {return self.phraseLoadingError;}
- (NSString *)validatePhrase:(HaoGouPhraseRow *)row column:(NSInteger)column {
    // SGAbbrDetail.saveAbbr: 的边界按原生反汇编核对；字符判断直接调用原生方法。
    if (column==0) {
        if (!row.abbreviation.length) return @"缩写不能为空";
        id detail=IvarValue(PhraseManager(),"m_abbrDetailController");
        if (!detail) detail=[(id)objc_getClass("SGAbbrDetail") new];
        if (!((BOOL(*)(id,SEL,id))objc_msgSend)(detail,sel_registerName("isAllEngCharacter:"),row.abbreviation)) return @"缩写只能是英文字符";
        if (row.abbreviation.length>21) return @"缩写长度不能大于21";
    } else if (column==1) {
        if (!row.phrase.length) return @"自定义短语不能为空";
        if ([row.phrase hasPrefix:@" "]) return @"自定义短语不能以空格开头";
        if ([row.phrase hasPrefix:@"\n"]) return @"自定义短语不能以换行开头";
        if ([row.phrase hasPrefix:@"\t"]) return @"自定义短语不能以制表符开头";
        if (row.phrase.length>30000) return @"自定义短语过长";
    } else if (column==2) {
        if (row.position.length!=1 || [@"123456789" rangeOfString:row.position].location==NSNotFound) return @"位置必须是 1–9";
    } else return @"无法编辑此短语单元格";
    return nil;
}
- (NSString *)validatePhrase:(HaoGouPhraseRow *)row {
    for (NSInteger column=0;column<3;column++) {
        NSString *error=[self validatePhrase:row column:column];if (error) return error;
    }
    for (HaoGouPhraseRow *other in [self phraseRows])
        if (![other.identifier isEqual:row.identifier] && [other.abbreviation isEqual:row.abbreviation] && [other.phrase isEqual:row.phrase]) return @"该自定义短语已经存在";
    return nil;
}
- (NSString *)savePhrase:(HaoGouPhraseRow *)row {
    NSString *error=[self validatePhrase:row];if (error) return error;
    id manager=PhraseManager();NSMutableArray *rows=IvarValue(manager,"m_abbrSetArrayAll");
    if (!rows) return @"自定义短语暂未加载，当前内容尚未保存";
    NSMutableDictionary *native=nil;
    for (NSMutableDictionary *item in rows) if ([PhraseIdentity(item) isEqual:row.identifier]) {native=item;break;}
    BOOL adding=!native;
    if (adding) {
        native=[@{@"isCheck":@"1",@"type":@"add"} mutableCopy];
        objc_setAssociatedObject(native,&PhraseRowIdentityKey,row.identifier,OBJC_ASSOCIATION_COPY_NONATOMIC);
        [rows addObject:native];
    } else if (![native[@"type"] isEqual:@"add"]) native[@"type"]=@"edit";
    native[@"abbrPy"]=row.abbreviation;native[@"abbrPhrase"]=row.phrase;native[@"pos"]=row.position;
    if (adding) ((void(*)(id,SEL,id))objc_msgSend)(manager,sel_registerName("addShowAbbrSetArray:"),native);
    BOOL saved=SavePhrases(manager);[self notifyChanged];
    return saved?nil:@"自定义短语未保存，修改仍保留在表格中，请重试提交";
}
- (NSString *)deletePhrases:(NSArray<NSString *> *)identifiers {
    id manager=PhraseManager();NSMutableArray *rows=IvarValue(manager,"m_abbrSetArrayAll");
    if (!rows) return @"自定义短语暂未加载，当前内容尚未删除";
    NSArray *previous=[rows copy];
    NSMutableArray *deleted=[NSMutableArray array],*pending=[NSMutableArray array],*types=[NSMutableArray array];
    for (NSMutableDictionary *row in rows) if ([identifiers containsObject:PhraseIdentity(row)]) {
        if ([row[@"type"] isEqual:@"add"]) [pending addObject:row];
        else {[deleted addObject:row];[types addObject:row[@"type"] ?: NSNull.null];row[@"type"]=@"del";}
    }
    // 尚未写入的新行没有文件下标，不能作为原生 del 操作提交。
    for (id row in pending) [rows removeObjectIdenticalTo:row];
    if (!deleted.count) {
        if (pending.count) {RebuildPhraseDisplay(manager);[self notifyChanged];}
        return nil;
    }
    BOOL saved=SavePhrases(manager);
    if (!saved) {
        for (NSUInteger i=0;i<deleted.count;i++) {
            if (types[i]==NSNull.null) [deleted[i] removeObjectForKey:@"type"];else deleted[i][@"type"]=types[i];
        }
        [rows setArray:previous];RebuildPhraseDisplay(manager);
    }
    if (saved) {
        [IvarValue(manager,"m_abbrSetTableView") reloadData];
    }
    [self notifyChanged];return saved?nil:@"短语未删除，内容仍保留在表格中，请重试";
}
- (NSDictionary<NSString *,id> *)statisticsSnapshot {
    NSMutableDictionary *snapshot=[HaoGouPrefsStatisticsSnapshot() mutableCopy];
    snapshot[@"saveFailed"]=@(self.statisticsSaveFailed);
    return snapshot;
}
- (void)refreshStatistics { HaoGouPrefsRequestStatistics(); }
- (void)openInputSourceGuard {
    self.message=nil;
    HaoGouPrefsOpenGuard(^(NSString *error){ self.message=error;[self notifyChanged]; });
}
- (void)openBackupWithAction:(HaoGouBackupAction)action {
    self.message=nil;
    HaoGouPrefsOpenBackup(action, ^(NSString *error){ self.message=error;[self notifyChanged]; });
}
- (void)openBackup { [self openBackupWithAction:HaoGouBackupActionChoose]; }
- (void)exportBackup { [self openBackupWithAction:HaoGouBackupActionExport]; }
- (void)importBackup { [self openBackupWithAction:HaoGouBackupActionImport]; }
- (NSDate *)lastBackupDate { return HaoGouPrefsLastBackupDate(); }
- (void)restoreAllDefaults {
    NSWindow *host=SettingsHost();if (!host || host.attachedSheet) return;
    NSAlert *alert=[NSAlert new];alert.messageText=@"恢复全部默认设置？";
    alert.informativeText=@"所有设置项会回到初始值，应用规则会全部关闭，已添加的应用名单保留。用户词库、学习记录、短语内容和输入统计不受影响。建议先备份，以便找回现在的设置。";
    NSButton *restore=[alert addButtonWithTitle:@"恢复默认设置"];restore.hasDestructiveAction=YES;
    [alert addButtonWithTitle:@"取消"];
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse result){
        if (result!=NSAlertFirstButtonReturn) return;
        for (Owner owner:{Common,KeyPress,Advance}) {
            id object=OwnerObject(owner);
            if ([object respondsToSelector:sel_registerName("setDefaultValues")]) SendVoid(object,"setDefaultValues");
        }
        // 原生默认值会打开桌面状态栏；设置里已不提供它，重置后保持关闭。
        [self setSettingValue:0 forKey:@"desktop.bar"];
        [self notifyChanged];
    }];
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

extern "C" void HaoGouSettingsBackendReloadRestoredProfile(void) {
    SendVoid(SendObject(NSClassFromString(@"SGInputConfig"),"sharedInstance"),"loadConfig");
    PrepareNativePages(YES);
    id manager=IvarValue(OwnerObject(Advance),"m_abbrManager");
    ((void(*)(id,SEL,BOOL))objc_msgSend)(manager,sel_registerName("loadData:"),YES);
    HaoGouSettingsBridgeBackend *backend=[HaoGouSettingsBridgeBackend shared];
    [backend.transientApplications removeAllObjects];
    backend.statisticsSaveFailed=NO;
    backend.message=nil;
}
