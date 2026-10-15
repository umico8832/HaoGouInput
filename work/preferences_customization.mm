#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <initializer_list>
#include <unistd.h>
#import "ui_helpers.h"
#import "local_settings.h"

static IMP OriginalInitPage, OriginalSwitchTab, OriginalRefreshTab, OriginalPrefGetter, OriginalRegisterProviders;
static IMP OriginalAnimationRect;
static const CGFloat SettingsContentWidth=540;
static const char StatisticsViewKey=1, StatisticsTimerKey=2;
static const char CommonSizeKey=3;
static const char NaturalContentSizeKey=4, SaveStatusObserverKey=5;
static const char ThemeAccessoryKey=6;
static __weak id ActiveSettingsController;
static NSInteger RequestedTab=1;
static BOOL HasExplicitOpenRequest;
static BOOL OpenRequestedTab(NSInteger index);

@interface SGOfflinePreferencesRuntime : NSObject
+ (id)currentController;
@end
@implementation SGOfflinePreferencesRuntime
+ (id)currentController { return ActiveSettingsController; }
@end

static id Object(id receiver, const char *selector) {
    SEL sel=sel_registerName(selector);
    return [receiver respondsToSelector:sel]?((id(*)(id,SEL))objc_msgSend)(receiver,sel):nil;
}
static void Void(id receiver, const char *selector, id value) {
    SEL sel=sel_registerName(selector);
    if ([receiver respondsToSelector:sel]) ((void(*)(id,SEL,id))objc_msgSend)(receiver,sel,value);
}
static NSString *ProfileRoot(void) {
    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
    NSString *path=Object(config,"preferencefilePath");
    return [path stringByDeletingLastPathComponent];
}
static id PreferenceGetter(id self, SEL selector, NSString *key) {
    id value=((id(*)(id,SEL,id))OriginalPrefGetter)(self,selector,key);
    if ([key isEqualToString:@"keyPreferenceTab"] && (!value || [value integerValue]<0 || [value integerValue]>3)) return @"1";
    return value;
}
static void RegisterLocalProviders(id self, SEL selector) {
    ((void(*)(id,SEL))OriginalRegisterProviders)(self,selector);
    for (const char *setter : {"setNetworkProvider:","setStatisticsProvider:","setScookieProvider:","setSogouServicesProvider:"}) Void(self,setter,nil);
}
static NSRect FixedAnimationRect(id self,SEL selector,NSRect content) {
    NSRect frame=((NSRect(*)(id,SEL,NSRect))OriginalAnimationRect)(self,selector,content);
    NSWindow *panel=Object(self,"m_panel");
    if (panel) objc_setAssociatedObject(panel,&NaturalContentSizeKey,[NSValue valueWithSize:content.size],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    frame.size.width=SettingsContentWidth;
    if (panel) {
        frame.origin.x=panel.frame.origin.x;
        frame.origin.y=NSMaxY(panel.frame)-frame.size.height;
    }
    return frame;
}

static BOOL NoncoreText(NSString *text) {
    for (NSString *word in @[@"语音",@"斗图",@"表情",@"手写",@"截图",@"OCR",@"图片转文字",@"文字识别",@"翻译",@"通讯录",@"皮肤商城",@"随机换肤",@"更多皮肤",@"云候选",@"云输入",@"云计算",@"检查更新",@"版本更新",@"自动更新",@"升级提醒",@"升级提示",@"皮肤推荐",@"推荐皮肤",@"跨设备",@"账号",@"帐号",@"登录",@"同步",@"反馈",@"官网",@"知乎",@"访问权限",@"辅助功能授权"])
        if ([text containsString:word]) return YES;
    return NO;
}
static BOOL NoncoreAction(SEL selector) {
    if (!selector) return NO;
    NSString *name=NSStringFromSelector(selector);
    for (NSString *word in @[@"speech",@"emoji",@"picface",@"handwriting",@"ocr",@"skinsegmentedctrlclick",@"contact",@"contanc",@"contance"]) if ([name.lowercaseString containsString:word]) return YES;
    static NSSet *actions;
    static dispatch_once_t once;
    dispatch_once(&once,^{actions=[NSSet setWithArray:@[
        @"setSpeechStatusItemState:",@"setPicFaceStatusItemState:",@"setShopStatusItemState:",
        @"setKeyEnableZhihu:",@"changeZhihu:",@"onClickEnableAccsAuth:",
        @"setKeyEmojiSwitch:",@"setKeySpeechSwitch:",@"setKeyPicFaceSwitch:",@"setKeyHandWritingSwitch:",@"setKeyOCRSwitch:",
        @"setCloudStatusState:",@"setEmojiStatusState:",@"setTextFaceStatusState:",
        @"setVersionUpdateNotice:",@"skinRecommendNotice:",@"moreSkin:",@"randomSkinChangeAction:"
    ]];});
    return [actions containsObject:name];
}
static void PruneView(NSView *view) {
    for (NSView *child in [view.subviews copy]) {
        NSString *text=@"";
        if ([child isKindOfClass:[NSButton class]]) text=[(NSButton *)child title] ?: @"";
        if ([child isKindOfClass:[NSTextField class]] && ![(NSTextField *)child isEditable]) text=[(NSTextField *)child stringValue] ?: @"";
        BOOL remove=NoncoreText(text);
        if ([child isKindOfClass:[NSControl class]]) remove|=NoncoreAction([(NSControl *)child action]);
        if ([child isKindOfClass:[NSPopUpButton class]]) for (NSMenuItem *item in [(NSPopUpButton *)child itemArray]) remove|=NoncoreAction(item.action);
        if (remove) { child.hidden=YES; if ([child isKindOfClass:[NSControl class]]) [(NSControl *)child setEnabled:NO]; }
        PruneView(child);
    }
}
static void PruneWindows(void) {
    for (NSWindow *window in NSApp.windows) {
        if (window.toolbar) {
            window.title=[HAOGOU_DISPLAY_NAME stringByAppendingString:@"设置"];
            window.toolbar.allowsUserCustomization=NO;
        }
        PruneView(window.contentView);
    }
}
static void PruneAppearance(id controller) {
    id keys=Object(controller,"m_controllerKeyPress");
    for (const char *getter : {"m_keyEmojiSwitchBtn","m_keySpeechSwitchBtn","m_keySpeechSwitchTextField","m_keyPicFaceSwitchBtn","m_keyHandWritingSwitchBtn","keyScreenshotSwitchBtn","keyOCRSwitchBtn"}) {
        NSView *view=Object(keys,getter);
        if ([view isKindOfClass:[NSView class]]) view.hidden=YES;
    }
    id facade=Object(controller,"m_controllerFacadeSet");
    NSView *gallery=Object(facade,"skinBgView");
    if ([gallery isKindOfClass:[NSView class]]) gallery.hidden=YES;
    NSView *preview=Object(facade,"m_skinPreView");
    if ([preview isKindOfClass:[NSView class]]) preview.hidden=YES;
    NSTableView *table=Object(facade,"m_skinTableView");
    if ([table isKindOfClass:[NSTableView class]]) table.enclosingScrollView.hidden=YES;
}

@interface HaoGouThemeAccessory : NSTitlebarAccessoryViewController
@property(strong) NSPopUpButton *choices;
@property(strong) NSTextField *status;
- (void)changeTheme:(id)sender;
@end
@implementation HaoGouThemeAccessory
- (instancetype)init {
    self=[super init];
    if (self) {
        self.layoutAttribute=NSLayoutAttributeBottom;
        self.view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,SettingsContentWidth,34)];
        self.view.autoresizingMask=NSViewWidthSizable;
        NSTextField *label=[NSTextField labelWithString:@"候选框主题"];
        label.frame=NSMakeRect(312,8,90,18); label.font=[NSFont systemFontOfSize:12];
        label.autoresizingMask=NSViewMinXMargin;
        [self.view addSubview:label];
        self.choices=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(402,4,118,26) pullsDown:NO];
        [self.choices addItemsWithTitles:@[@"深色",@"浅色"]];
        self.choices.identifier=@"haogouCandidateTheme";
        self.choices.autoresizingMask=NSViewMinXMargin;
        self.choices.target=self; self.choices.action=@selector(changeTheme:);
        NSDictionary *values=HaoGouReadLocalSettings(nil);
        [self.choices selectItemAtIndex:[values[@"theme"] isEqual:@"2"]?0:1];
        [self.view addSubview:self.choices];
        self.status=[NSTextField labelWithString:@""];
        self.status.frame=NSMakeRect(20,8,280,18); self.status.font=label.font;
        self.status.textColor=NSColor.systemRedColor;
        [self.view addSubview:self.status];
    }
    return self;
}
- (void)changeTheme:(id)sender {
    NSError *error=nil;
    BOOL saved=HaoGouApplyLocalSettings(@{@"theme":self.choices.indexOfSelectedItem==0?@"2":@"1"},&error);
    self.status.stringValue=saved?@"":@"主题未保存，请检查磁盘空间和权限。";
    if (!saved) {
        NSDictionary *values=HaoGouReadLocalSettings(nil);
        [self.choices selectItemAtIndex:[values[@"theme"] isEqual:@"2"]?0:1];
    }
}
@end

@interface SGOfflineStatisticsView : NSView
@property(strong) NSTextField *today;
@property(strong) NSTextField *total;
@property(strong) NSTextField *status;
@property BOOL saveFailed;
- (void)refresh;
@end
@implementation SGOfflineStatisticsView
- (NSTextField *)label:(NSString *)text frame:(NSRect)frame size:(CGFloat)size {
    NSTextField *field=[NSTextField labelWithString:text];
    field.frame=frame; field.font=[NSFont systemFontOfSize:size];
    field.textColor=NSColor.labelColor;
    [self addSubview:field]; return field;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self=[super initWithFrame:frame];
    if (self) {
        CGFloat top=frame.size.height-70;
        CGFloat right=frame.size.width/2+20;
        CGFloat column=frame.size.width/2-56;
        [self label:@"本地字数统计" frame:NSMakeRect(36,top,frame.size.width-72,32) size:24];
        [self label:@"今日输入" frame:NSMakeRect(40,top-74,column,25) size:15];
        [self label:@"累计输入" frame:NSMakeRect(right,top-74,column,25) size:15];
        self.today=[self label:@"—" frame:NSMakeRect(38,top-132,column,52) size:40];
        self.total=[self label:@"—" frame:NSMakeRect(right-2,top-132,column,52) size:40];
        self.today.font=[NSFont monospacedDigitSystemFontOfSize:40 weight:NSFontWeightMedium];
        self.total.font=self.today.font;
        [self label:@"沿用输入法的计字规则，记录保存在本机。" frame:NSMakeRect(40,top-192,frame.size.width-80,24) size:13];
        self.status=[self label:@"切换到好狗输入法后更新。" frame:NSMakeRect(40,top-230,frame.size.width-80,24) size:12];
        self.status.textColor=NSColor.secondaryLabelColor;
        __weak SGOfflineStatisticsView *weakSelf=self;
        id observer=[[NSDistributedNotificationCenter defaultCenter] addObserverForName:@"dev.haogou.statisticsSaveStatus" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            weakSelf.saveFailed=![note.userInfo[@"saved"] boolValue];
            if (weakSelf.saveFailed) weakSelf.status.stringValue=@"字数暂未保存，请检查磁盘空间和数据目录权限。";
            else [weakSelf refresh];
        }];
        objc_setAssociatedObject(self,&SaveStatusObserverKey,observer,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self refresh];
    }
    return self;
}
- (void)dealloc {
    id observer=objc_getAssociatedObject(self,&SaveStatusObserverKey);
    if (observer) [[NSDistributedNotificationCenter defaultCenter] removeObserver:observer];
}
- (void)refresh {
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:@"dev.haogou.requestLocalStatistics" object:nil];
    NSString *path=[ProfileRoot() stringByAppendingPathComponent:@"LocalInputStatistics.plist"];
    NSDictionary *snapshot=[NSDictionary dictionaryWithContentsOfFile:path];
    NSNumber *total=snapshot[@"total"], *today=snapshot[@"today"];
    if (![total isKindOfClass:[NSNumber class]] || ![today isKindOfClass:[NSNumber class]]) return;
    NSDateFormatter *day=[NSDateFormatter new]; day.dateFormat=@"yyyy-MM-dd";
    NSString *currentDay=[day stringFromDate:NSDate.date];
    if (![snapshot[@"day"] isEqualToString:currentDay]) today=@0;
    NSNumberFormatter *number=[NSNumberFormatter new]; number.numberStyle=NSNumberFormatterDecimalStyle;
    HaoGouFitNumber(self.today,[number stringFromNumber:today]);
    HaoGouFitNumber(self.total,[number stringFromNumber:total]);
    NSDate *updated=snapshot[@"updated"];
    if ([updated isKindOfClass:[NSDate class]]) {
        NSDateFormatter *clock=[NSDateFormatter new]; clock.dateFormat=@"HH:mm:ss";
        self.status.stringValue=[NSString stringWithFormat:@"最近更新：%@",[clock stringFromDate:updated]];
    }
    if (self.saveFailed) self.status.stringValue=@"字数暂未保存，请检查磁盘空间和数据目录权限。";
}
@end

static void ShowStatistics(id controller) {
    NSWindow *previousPanel=Object(controller,"m_panel");
    HaoGouUnwrapPanel(previousPanel);
    NSRect previousFrame=previousPanel.frame;
    NSValue *commonSize=objc_getAssociatedObject(controller,&CommonSizeKey);
    SGOfflineStatisticsView *previousStatistics=objc_getAssociatedObject(controller,&StatisticsViewKey);
    if (commonSize && previousPanel.contentView==previousStatistics) [previousPanel setContentSize:commonSize.sizeValue];
    ((void(*)(id,SEL,NSInteger))OriginalSwitchTab)(controller,sel_registerName("toolbarWillSwitchToIndex:"),1);
    NSWindow *panel=Object(controller,"m_panel");
    if (!panel) return;
    if (!objc_getAssociatedObject(controller,&CommonSizeKey)) objc_setAssociatedObject(controller,&CommonSizeKey,[NSValue valueWithSize:panel.contentView.bounds.size],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SGOfflineStatisticsView *view=objc_getAssociatedObject(controller,&StatisticsViewKey);
    if (!view) {
        view=[[SGOfflineStatisticsView alloc] initWithFrame:NSMakeRect(0,0,SettingsContentWidth,370)];
        objc_setAssociatedObject(controller,&StatisticsViewKey,view,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    panel.contentView=view;
    [panel setContentSize:NSMakeSize(SettingsContentWidth,370)];
    NSRect frame=panel.frame;
    if (previousPanel) {
        frame.origin.x=previousFrame.origin.x;
        frame.origin.y=NSMaxY(previousFrame)-frame.size.height;
        [panel setFrame:frame display:YES];
    }
    [view refresh];
    PruneWindows();
    objc_setAssociatedObject(panel,&NaturalContentSizeKey,[NSValue valueWithSize:NSMakeSize(SettingsContentWidth,370)],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    HaoGouFitPanel(panel,NSMakeSize(SettingsContentWidth,370),(panel.screen ?: NSScreen.mainScreen).visibleFrame);
}
static void SwitchTab(id self, SEL selector, NSInteger index) {
    if (index<0 || index>3) return;
    if (index==0) { ShowStatistics(self); return; }
    NSWindow *panel=Object(self,"m_panel");
    HaoGouUnwrapPanel(panel);
    SGOfflineStatisticsView *statistics=objc_getAssociatedObject(self,&StatisticsViewKey);
    if (panel.contentView==statistics) {
        NSView *common=Object(Object(self,"commonViewViewController"),"view");
        if (common) {
            NSValue *size=objc_getAssociatedObject(self,&CommonSizeKey);
            if (size) {
                [panel setContentSize:size.sizeValue];
                objc_setAssociatedObject(panel,&NaturalContentSizeKey,size,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            panel.contentView=common; common.hidden=NO;
        }
    }
    ((void(*)(id,SEL,NSInteger))OriginalSwitchTab)(self,selector,index);
    PruneAppearance(self);
    PruneWindows();
    NSValue *natural=objc_getAssociatedObject(panel,&NaturalContentSizeKey);
    HaoGouFitPanel(panel,natural?natural.sizeValue:panel.contentView.bounds.size,(panel.screen ?: NSScreen.mainScreen).visibleFrame);
}
static void RefreshTab(id self, SEL selector, int index) {
    if (index==4 || index==5) return;
    NSToolbar *toolbar=Object(self,"m_toolbar");
    NSToolbarItem *item=Object(self,"itemUser");
    if ([toolbar.selectedItemIdentifier isEqualToString:item.itemIdentifier]) { ShowStatistics(self); return; }
    ((void(*)(id,SEL,int))OriginalRefreshTab)(self,selector,index);
    PruneAppearance(self);
    PruneWindows();
}
static void InitPage(id self, SEL selector) {
    ActiveSettingsController=self;
    ((void(*)(id,SEL))OriginalInitPage)(self,selector);
    NSToolbar *toolbar=Object(self,"m_toolbar");
    NSToolbarItem *statistics=Object(self,"itemUser");
    if ([statistics isKindOfClass:[NSToolbarItem class]]) {
        statistics.label=@"字数统计"; statistics.paletteLabel=@"字数统计"; statistics.toolTip=@"查看本地每日和累计字数";
        statistics.image=[NSImage imageNamed:@"all_input_icon"];
    }
    NSToolbarItem *cross=Object(self,"itemCrossDevice");
    NSToolbarItem *appearance=Object(self,"itemFacade");
    for (NSInteger i=toolbar.items.count-1;i>=0;i--) {
        NSString *identifier=toolbar.items[i].itemIdentifier;
        if ([identifier isEqualToString:cross.itemIdentifier] || [identifier isEqualToString:appearance.itemIdentifier]) [toolbar removeItemAtIndex:i];
    }
    toolbar.allowsUserCustomization=NO;
    NSWindow *panel=Object(self,"m_panel");
    if (!objc_getAssociatedObject(self,&ThemeAccessoryKey)) {
        HaoGouThemeAccessory *themes=[HaoGouThemeAccessory new];
        [panel addTitlebarAccessoryViewController:themes];
        objc_setAssociatedObject(self,&ThemeAccessoryKey,themes,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    panel.contentMinSize=NSMakeSize(SettingsContentWidth,0);
    panel.contentMaxSize=NSMakeSize(SettingsContentWidth,CGFLOAT_MAX);
    __weak id weakController=self;
    NSTimer *timer=[NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer){
        id controller=weakController;
        if (!controller) { [timer invalidate]; return; }
        SGOfflineStatisticsView *view=objc_getAssociatedObject(controller,&StatisticsViewKey);
        if (view.window.isVisible) [view refresh];
        PruneWindows();
    }];
    objc_setAssociatedObject(self,&StatisticsTimerKey,timer,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PruneWindows();
    if ([[NSProcessInfo processInfo].environment[@"SGOFF_SETTINGS_TAB"] isEqualToString:@"0"]) {
        toolbar.selectedItemIdentifier=statistics.itemIdentifier;
        ShowStatistics(self);
    }
    NSInteger initial=[[NSProcessInfo processInfo].environment[@"SGOFF_SETTINGS_TAB"] isEqualToString:@"0"]?0:1;
    dispatch_async(dispatch_get_main_queue(),^{OpenRequestedTab(HasExplicitOpenRequest?RequestedTab:initial);});
}
static BOOL OpenRequestedTab(NSInteger index) {
    RequestedTab=index==0?0:1;
    id controller=ActiveSettingsController;
    if (!controller) {
        id delegate=NSApp.delegate;
        NSMutableDictionary *info=Object(delegate,"userInfo");
        if (![info isKindOfClass:NSMutableDictionary.class] || ![delegate respondsToSelector:sel_registerName("loadXib:args:")]) return NO;
        [info removeObjectForKey:@"SGPreferences"];
        ((void(*)(id,SEL,id,id))objc_msgSend)(delegate,sel_registerName("loadXib:args:"),@"SGPreferences",@{@"keyPreferenceTab":@(RequestedTab).stringValue});
        controller=ActiveSettingsController;
    }
    if (!controller) return NO;
    NSToolbar *toolbar=Object(controller,"m_toolbar");
    if (toolbar.items.count>RequestedTab) toolbar.selectedItemIdentifier=toolbar.items[RequestedTab].itemIdentifier;
    SwitchTab(controller,sel_registerName("toolbarWillSwitchToIndex:"),RequestedTab);
    NSWindow *panel=Object(controller,"m_panel");
    [NSApp activateIgnoringOtherApps:YES];
    [panel makeKeyAndOrderFront:nil];
    return panel.isVisible;
}
static BOOL ReopenPreferences(id self,SEL selector,NSApplication *application,BOOL visible) {
    OpenRequestedTab(HasExplicitOpenRequest?RequestedTab:1);
    return YES;
}
__attribute__((constructor)) static void CustomizePreferences(void) {
    for (NSString *name in @[@"dev.haogou.openLocalPreferences",@"dev.sgoff.openLocalPreferences",@"dev.haogou.openLocalStatistics",@"dev.sgoff.openLocalStatistics"]) {
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            NSString *target=note.userInfo[@"target"];
            if (target && ![target isEqual:NSBundle.mainBundle.bundleIdentifier]) return;
            NSInteger index=[note.name hasSuffix:@"openLocalStatistics"]?0:[note.userInfo[@"tab"] integerValue];
            HasExplicitOpenRequest=YES;
            if (OpenRequestedTab(index) && note.userInfo[@"request"]) {
                [[NSDistributedNotificationCenter defaultCenter] postNotificationName:@"dev.haogou.preferencesOpened" object:NSBundle.mainBundle.bundleIdentifier userInfo:@{@"request":note.userInfo[@"request"]} deliverImmediately:YES];
            }
        }];
    }
    Class delegate=objc_getClass("SogouPreferenceAppDelegate");
    class_replaceMethod(delegate,sel_registerName("applicationShouldHandleReopen:hasVisibleWindows:"),(IMP)ReopenPreferences,"B28@0:8@16B24");
    Class config=objc_getClass("SGInputConfig");
    OriginalPrefGetter=method_setImplementation(class_getInstanceMethod(config,sel_registerName("objectForKey:")),(IMP)PreferenceGetter);
    Class cls=objc_getClass("SGPreferenceController");
    Method animation=class_getInstanceMethod(cls,sel_registerName("getAnimationRc:"));
    if (!animation || strcmp(method_getTypeEncoding(animation),"{CGRect={CGPoint=dd}{CGSize=dd}}48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16")!=0) _exit(75);
    OriginalAnimationRect=method_setImplementation(animation,(IMP)FixedAnimationRect);
    OriginalSwitchTab=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("toolbarWillSwitchToIndex:")),(IMP)SwitchTab);
    OriginalInitPage=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("initLoadPage")),(IMP)InitPage);
    OriginalRefreshTab=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("refreshTab:")),(IMP)RefreshTab);
    Class service=objc_getClass("SGKernelService");
    OriginalRegisterProviders=method_setImplementation(class_getInstanceMethod(service,sel_registerName("registerAllHostProviders")),(IMP)RegisterLocalProviders);
}
