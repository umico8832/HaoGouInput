#import <Foundation/Foundation.h>
#include <memory>
#include <atomic>
#include <initializer_list>
#include <pwd.h>
#include <sandbox.h>
#include <unistd.h>
#import <objc/runtime.h>
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <objc/message.h>
#import "statistics_storage.h"
#import "offline_network.h"
#import "data_access_lock.h"
#ifdef SG_OFF_PREFERENCES
#import "preferences_runtime.h"
#else
#import "input_core_adapter.h"
#import "input_source_guard_input.h"
#include <dlfcn.h>
#endif
#ifdef HAOGOU_TEST_SANDBOX
#import "test_isolation.h"
#endif

void HaoGouInstallDictionaryImport(NSString *dataRoot);

static IMP OriginalSettingGetter;
static IMP OriginalInputMenu;
static IMP OriginalDeactivateServer;
static HaoGouStatisticsWriter *StatisticsWriter;
static std::atomic_bool StatisticsSaveFailed(false);
static int DataAccessDescriptor=-1;
static pid_t BackupPreparedHelperPID;
static CFAbsoluteTime BackupPreparedAt;
static BOOL ValidBackupRequest(NSNotification *note) {
    NSString *request=note.userInfo[@"request"];
    NSNumber *pid=note.userInfo[@"pid"];
    if (![request isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:request] ||
        ![pid isKindOfClass:NSNumber.class] || pid.intValue<=1 || ![note.userInfo[@"source"] isEqual:HAOGOU_INPUT_SOURCE]) return NO;
    NSString *host=NSBundle.mainBundle.bundlePath;
#ifdef SG_OFF_PREFERENCES
    host=host.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
#endif
    NSRunningApplication *helper=[NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
    return [helper.bundleURL.path isEqual:[host stringByAppendingPathComponent:@"Contents/Helpers/HaoGouBackup.app"]];
}
static IMP OriginalStatisticsPopoverLoad;
static NSUInteger SettingsRequestGeneration;
static NSString *SettingsRequestID;
static BOOL SettingsRequestAcknowledged;
static IMP OriginalDictionaryFileReader;
static NSDictionary *HostProgramInfo;
static IMP OriginalStatisticsStatusValue;
static IMP OriginalPhraseObserver,OriginalPhraseRemoval,OriginalPhrasePost;
static NSString *PhraseNotification(NSString *name) {
    return [name isEqual:@"kSogouNotifiyToSogouInputAbbrChange"]?[HAOGOU_INPUT_SOURCE stringByAppendingString:@".customPhrasesChanged"]:name;
}
static void PhraseObserver(id object,SEL selector,id observer,SEL action,NSString *name,id sender) {
    ((void(*)(id,SEL,id,SEL,id,id))OriginalPhraseObserver)(object,selector,observer,action,PhraseNotification(name),sender);
}
static void PhraseRemoval(id object,SEL selector,id observer,NSString *name,id sender) {
    ((void(*)(id,SEL,id,id,id))OriginalPhraseRemoval)(object,selector,observer,PhraseNotification(name),sender);
}
static void PhrasePost(id object,SEL selector,NSString *name,id sender,NSDictionary *info) {
    ((void(*)(id,SEL,id,id,id))OriginalPhrasePost)(object,selector,PhraseNotification(name),sender,info);
}
static void InstallPhraseNotifications(void) {
    Class center=NSDistributedNotificationCenter.class;
    struct Hook {SEL selector;IMP replacement;IMP *original;unsigned arguments;};
    const Hook hooks[]={
        {@selector(addObserver:selector:name:object:),(IMP)PhraseObserver,&OriginalPhraseObserver,6},
        {@selector(removeObserver:name:object:),(IMP)PhraseRemoval,&OriginalPhraseRemoval,5},
        {@selector(postNotificationName:object:userInfo:),(IMP)PhrasePost,&OriginalPhrasePost,5},
    };
    for (const auto &hook:hooks) {
        Method method=class_getInstanceMethod(center,hook.selector);
        if (!method || method_getNumberOfArguments(method)!=hook.arguments) _exit(78);
        *hook.original=method_getImplementation(method);
        class_replaceMethod(center,hook.selector,hook.replacement,method_getTypeEncoding(method));
    }
}

static void CountOnlyStatusValue(id object,SEL selector,NSInteger value) {
    ((void(*)(id,SEL,NSInteger))OriginalStatisticsStatusValue)(object,selector,value & ~NSInteger(1));
}
static void NoSpeedNumber(id object,SEL selector,NSInteger value) {}
static void NoSpeedNumberAndUnit(id object,SEL selector,NSInteger value,id unit) {}
static NSInteger NoInputSpeed(id object,SEL selector) { return 0; }
static void InstallCountOnlyStatusView(void) {
    Class view=objc_getClass("SGInputStatusItemView");
    struct Replacement {const char *name;const char *type;IMP implementation;};
    const Replacement hooks[]={
        {"setStatusItemValue:","v24@0:8q16",(IMP)CountOnlyStatusValue},
        {"updateSpeedNumber:","v24@0:8q16",(IMP)NoSpeedNumber},
        {"setSpeedNumber:unit:","v32@0:8q16@24",(IMP)NoSpeedNumberAndUnit},
    };
    for (const auto &hook:hooks) {
        Method method=class_getInstanceMethod(view,sel_registerName(hook.name));
        if (!method || strcmp(method_getTypeEncoding(method),hook.type)!=0) _exit(78);
    }
    for (const auto &hook:hooks) {
        IMP original=method_setImplementation(class_getInstanceMethod(view,sel_registerName(hook.name)),hook.implementation);
        if (strcmp(hook.name,"setStatusItemValue:")==0) OriginalStatisticsStatusValue=original;
    }
}

static id LocalProgramInfo(id object,SEL selector,NSString *path) {
    if ([path isKindOfClass:NSString.class] &&
        ([path isEqualToString:@"/Library/Input Methods/SGOffInput.app/Contents/Info.plist"] ||
         [path isEqualToString:@"/Library/Input Methods/SogouInput.app/Contents/Info.plist"])) return HostProgramInfo;
    return ((id(*)(id,SEL,id))OriginalDictionaryFileReader)(object,selector,path);
}

static id OfflineAddressBook(id object, SEL selector) { return nil; }
static void NoAuxiliaryTaskRegistration(id object,SEL selector) {}
static void DisableSystemAddressBook(void) {
    Class addressBook=objc_getClass("ABAddressBook");
#ifndef SG_OFF_PREFERENCES
    if (!addressBook) _exit(74);
#endif
    if (!addressBook) return;
    for (const char *name : {"sharedAddressBook","addressBook"}) {
        SEL selector=sel_registerName(name);
        Method method=class_getClassMethod(addressBook,selector);
        if (!method || method_getNumberOfArguments(method)!=2) _exit(74);
        char *type=method_copyReturnType(method);
        BOOL valid=type && type[0]=='@';
        free(type);
        if (!valid) _exit(74);
        class_replaceMethod(object_getClass(addressBook),selector,(IMP)OfflineAddressBook,method_getTypeEncoding(method));
    }
}

#ifndef SG_OFF_PREFERENCES
// 弹窗底部整行可点的文字按钮，悬停时画圆角高亮，像控制中心模块底部的设置行。
@interface HaoGouPopoverActionRow : NSView
@property (nonatomic,copy) NSString *title;
@property (nonatomic,weak) id target;
@property (nonatomic) SEL action;
@end
@implementation HaoGouPopoverActionRow {
    BOOL _hovered,_pressed;
    NSTrackingArea *_tracking;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking=[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited|NSTrackingActiveAlways|NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)viewWillMoveToWindow:(NSWindow *)window { _hovered=_pressed=NO;self.needsDisplay=YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseEntered:(NSEvent *)event { _hovered=YES;self.needsDisplay=YES; }
- (void)mouseExited:(NSEvent *)event { _hovered=NO;self.needsDisplay=YES; }
- (BOOL)containsEvent:(NSEvent *)event { return NSPointInRect([self convertPoint:event.locationInWindow fromView:nil],self.bounds); }
- (void)mouseDown:(NSEvent *)event { _pressed=YES;self.needsDisplay=YES; }
- (void)mouseDragged:(NSEvent *)event { _pressed=[self containsEvent:event];self.needsDisplay=YES; }
- (void)mouseUp:(NSEvent *)event {
    BOOL inside=[self containsEvent:event];
    _pressed=NO;
    self.needsDisplay=YES;
    if (inside) [self accessibilityPerformPress];
}
- (void)drawRect:(NSRect)dirtyRect {
    if (_hovered||_pressed) {
        [[NSColor.labelColor colorWithAlphaComponent:_pressed?0.16:0.09] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:6 yRadius:6] fill];
    }
    NSDictionary *attributes=@{NSFontAttributeName:[NSFont systemFontOfSize:13],NSForegroundColorAttributeName:NSColor.labelColor};
    NSSize size=[self.title sizeWithAttributes:attributes];
    [self.title drawAtPoint:NSMakePoint(10,floor((NSHeight(self.bounds)-size.height)/2)) withAttributes:attributes];
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel { return self.title; }
- (BOOL)accessibilityPerformPress {
    if (!self.target || !self.action) return NO;
    ((void(*)(id,SEL,id))objc_msgSend)(self.target,self.action,self);
    return YES;
}
@end
static void OpenLocalPreferences(BOOL statistics) {
    NSUInteger generation=++SettingsRequestGeneration;
    SettingsRequestID=NSUUID.UUID.UUIDString;
    SettingsRequestAcknowledged=NO;
    NSString *requestID=SettingsRequestID;
    NSString *path=[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:[@"Contents/" stringByAppendingString:HAOGOU_SETTINGS_BUNDLE]];
    NSWorkspaceOpenConfiguration *configuration=[NSWorkspaceOpenConfiguration configuration];
    configuration.arguments=@[@"-SGPreferences",@"-1"];
    configuration.environment=@{@"SGOFF_SETTINGS_TAB":statistics?@"0":@"1"};
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:path] configuration:configuration completionHandler:^(NSRunningApplication *app,NSError *error){
        if (app) dispatch_async(dispatch_get_main_queue(),^{
            for (NSUInteger attempt=0;attempt<24;attempt++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,attempt*250*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                if (generation==SettingsRequestGeneration && !SettingsRequestAcknowledged) [[NSDistributedNotificationCenter defaultCenter] postNotificationName:@"dev.haogou.openLocalPreferences" object:nil userInfo:@{@"tab":@(statistics?0:1),@"request":requestID,@"target":HAOGOU_SETTINGS_IDENTIFIER} deliverImmediately:YES];
            });
        });
        else NSLog(@"HaoGou settings launch failed (%@:%ld)",error.domain,(long)error.code);
    }];
}
static void OpenSettingsAction(id self,SEL selector,id sender) { OpenLocalPreferences(NO); }
static void OpenStatisticsAction(id self,SEL selector,id sender) { OpenLocalPreferences(YES); }
static void OpenPopoverStatistics(id object,SEL selector,id sender) {
    [((NSViewController *)object).view.window close];
    OpenLocalPreferences(YES);
}
static void OpenPopoverStatisticsPage(id object,SEL selector) { OpenPopoverStatistics(object,selector,nil); }
static id PopoverObject(id object,const char *name) { return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(name)); }
static const void *PopoverTodayKey=&PopoverTodayKey;
static const void *PopoverTotalKey=&PopoverTotalKey;
// 数字用圆体半粗，后面跟小号次要色“字”，与设置统计页一致；两列共用一个字号，数字太长时一起缩小。
static NSAttributedString *PopoverCount(NSInteger value,CGFloat size) {
    NSString *number=[NSNumberFormatter localizedStringFromNumber:@(value) numberStyle:NSNumberFormatterDecimalStyle];
    NSFont *base=[NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightSemibold];
    NSFontDescriptor *rounded=[base.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded];
    NSFont *font=(rounded?[NSFont fontWithDescriptor:rounded size:size]:nil)?:base;
    NSMutableAttributedString *text=[[NSMutableAttributedString alloc] initWithString:number attributes:@{NSFontAttributeName:font,NSForegroundColorAttributeName:NSColor.labelColor}];
    [text addAttribute:NSKernAttributeName value:@3 range:NSMakeRange(number.length-1,1)];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"字" attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:12],NSForegroundColorAttributeName:NSColor.secondaryLabelColor}]];
    return text;
}
static void SetPopoverCounts(NSTextField *today,NSTextField *total,NSInteger todayValue,NSInteger totalValue) {
    // 标签自带左右各 2 点的内边距，量宽时扣掉。
    CGFloat size=26,room=NSWidth(today.frame)-6;
    while (size>14 && MAX(PopoverCount(todayValue,size).size.width,PopoverCount(totalValue,size).size.width)>room) size--;
    today.attributedStringValue=PopoverCount(todayValue,size);
    total.attributedStringValue=PopoverCount(totalValue,size);
}
static void RefreshCountOnlyPopover(id object,SEL selector) {
    id stats=(id)objc_getClass("SGEngineStats");
    NSInteger total=((NSInteger(*)(id,SEL))objc_msgSend)(stats,sel_registerName("totalInput"));
    NSInteger today=((NSInteger(*)(id,SEL,long))objc_msgSend)(stats,sel_registerName("wordCountByDay:"),(long)NSDate.date.timeIntervalSince1970);
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(object,sel_registerName("setAllInputCount:"),total);
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(object,sel_registerName("setTodayInputCount:"),today);
    NSTextField *todayField=objc_getAssociatedObject(object,PopoverTodayKey),*totalField=objc_getAssociatedObject(object,PopoverTotalKey);
    if (todayField && totalField) SetPopoverCounts(todayField,totalField,today,total);
}
static void RefreshCountOnlyStatus(id object,SEL selector) {
    id stats=(id)objc_getClass("SGEngineStats");
    id view=PopoverObject(object,"statView");
    NSInteger today=((NSInteger(*)(id,SEL,long))objc_msgSend)(stats,sel_registerName("wordCountByDay:"),(long)NSDate.date.timeIntervalSince1970);
    NSInteger total=((NSInteger(*)(id,SEL))objc_msgSend)(stats,sel_registerName("totalInput"));
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(view,sel_registerName("updateTodayNumber:"),today);
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(view,sel_registerName("updateAllNumber:"),total);
}
// 弹窗换成两列“今天 | 累计”，底部一行“输入统计…”打开设置统计页。原生子视图全部移除，计数仍由 reloadData 刷新。
static void CompactStatisticsPopover(id object,SEL selector) {
    ((void(*)(id,SEL))OriginalStatisticsPopoverLoad)(object,selector);
    NSViewController *controller=object;
    NSView *view=controller.view;
    [NSLayoutConstraint deactivateConstraints:view.constraints];
    for (NSView *child in [view.subviews copy]) {
        if ([child isKindOfClass:NSControl.class]) {[(NSControl *)child setTarget:nil];[(NSControl *)child setAction:NULL];}
        [child removeFromSuperview];
    }
    const CGFloat width=300,height=116,inset=16,gap=12,column=(width-inset*2-gap)/2;
    view.autoresizesSubviews=NO;
    view.frame=NSMakeRect(0,0,width,height);
    controller.preferredContentSize=view.frame.size;
    NSArray *titles=@[@"今天",@"累计"];
    for (NSUInteger index=0;index<titles.count;index++) {
        CGFloat x=inset+(column+gap)*index;
        NSTextField *title=[NSTextField labelWithString:titles[index]];
        title.font=[NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        title.textColor=NSColor.secondaryLabelColor;
        title.frame=NSMakeRect(x,86,column,16);
        [view addSubview:title];
        NSTextField *count=[NSTextField labelWithString:@""];
        count.frame=NSMakeRect(x,52,column,32);
        count.lineBreakMode=NSLineBreakByClipping;
        count.accessibilityLabel=titles[index];
        [view addSubview:count];
        objc_setAssociatedObject(object,index==0?PopoverTodayKey:PopoverTotalKey,count,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSBox *separator=[[NSBox alloc] initWithFrame:NSMakeRect(12,40,width-24,1)];
    separator.boxType=NSBoxSeparator;
    [view addSubview:separator];
    HaoGouPopoverActionRow *row=[[HaoGouPopoverActionRow alloc] initWithFrame:NSMakeRect(6,6,width-12,28)];
    row.title=@"输入统计…";
    row.target=object;
    row.action=sel_registerName("openInputStatPanel:");
    row.accessibilityHelp=@"在设置中查看输入统计";
    [view addSubview:row];
    RefreshCountOnlyPopover(object,sel_registerName("reloadData"));
}
static void InstallStatisticsPopover(void) {
    Class controller=objc_getClass("SGInputStatPopViewController");
    Class number=objc_getClass("SGCustomTextField");
    Method units=class_getInstanceMethod(number,sel_registerName("otherAttributeDict"));
    Method setUnits=class_getInstanceMethod(number,sel_registerName("setOtherAttributeDict:"));
    if (!units || strcmp(method_getTypeEncoding(units),"@16@0:8")!=0 || !setUnits || strcmp(method_getTypeEncoding(setUnits),"v24@0:8@16")!=0) _exit(78);
    struct Replacement {const char *name;const char *type;IMP implementation;};
    const Replacement hooks[]={
        {"viewDidLoad","v16@0:8",(IMP)CompactStatisticsPopover},
        {"reloadData","v16@0:8",(IMP)RefreshCountOnlyPopover},
        {"openInputStatPre","v16@0:8",(IMP)OpenPopoverStatisticsPage},
        {"openInputStatPanel:","v24@0:8@16",(IMP)OpenPopoverStatistics},
    };
    struct Required {Class owner;const char *name;const char *type;};
    const Required required[]={
        {object_getClass((id)objc_getClass("SGEngineStats")),"totalInput","q16@0:8"},
        {object_getClass((id)objc_getClass("SGEngineStats")),"wordCountByDay:","q24@0:8q16"},
        {controller,"setAllInputCount:","v24@0:8q16"},
        {controller,"setTodayInputCount:","v24@0:8q16"},
        {objc_getClass("SGInputStatStatusView"),"updateNumbers","v16@0:8"},
        {objc_getClass("SGInputStatusItemView"),"updateTodayNumber:","v24@0:8q16"},
        {objc_getClass("SGInputStatusItemView"),"updateAllNumber:","v24@0:8q16"},
        {objc_getClass("SGPyConversionEngine"),"getInputCurrentSpeed","q16@0:8"},
    };
    for (const auto &entry:required) {
        Method method=class_getInstanceMethod(entry.owner,sel_registerName(entry.name));
        if (!method || strcmp(method_getTypeEncoding(method),entry.type)!=0) _exit(78);
    }
    for (const auto &hook:hooks) {
        Method method=class_getInstanceMethod(controller,sel_registerName(hook.name));
        if (!method || strcmp(method_getTypeEncoding(method),hook.type)!=0) _exit(78);
    }
    for (const auto &hook:hooks) {
        IMP original=method_setImplementation(class_getInstanceMethod(controller,sel_registerName(hook.name)),hook.implementation);
        if (strcmp(hook.name,"viewDidLoad")==0) OriginalStatisticsPopoverLoad=original;
    }
    method_setImplementation(class_getInstanceMethod(objc_getClass("SGInputStatStatusView"),sel_registerName("updateNumbers")),(IMP)RefreshCountOnlyStatus);
    method_setImplementation(class_getInstanceMethod(objc_getClass("SGPyConversionEngine"),sel_registerName("getInputCurrentSpeed")),(IMP)NoInputSpeed);
}
static BOOL QueueLocalStatistics(void) {
    Class stats=objc_getClass("SGEngineStats");
    if (!stats) return NO;
    NSDate *now=NSDate.date;
    NSInteger total=((NSInteger(*)(id,SEL))objc_msgSend)((id)stats,sel_registerName("totalInput"));
    NSInteger today=((NSInteger(*)(id,SEL,long))objc_msgSend)((id)stats,sel_registerName("wordCountByDay:"),(long)now.timeIntervalSince1970);
    if (total<0 || today<0) return NO;
    id config=((id(*)(id,SEL))objc_msgSend)((id)objc_getClass("SGInputConfig"),sel_registerName("sharedInstance"));
    NSString *prefs=((id(*)(id,SEL))objc_msgSend)(config,sel_registerName("preferencefilePath"));
    NSString *path=[[prefs stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"LocalInputStatistics.plist"];
    if (!path.length) return NO;
    NSString *day=HaoGouStatisticsDayKey(now);
    [StatisticsWriter enqueueSnapshot:@{@"total":@(total),@"today":@(today),@"day":day,@"updated":now} toPath:path];
    return YES;
}
static BOOL SaveStatisticsForBackup(void) {
    if (!QueueLocalStatistics()) return NO;
    // 6.25.1.11973 的 GetUszTotalInput 从 0xa6 号存储取数。正常学习保存不会强制写出这个存储。
    constexpr int userZoneType = 0xa6;
    auto manager = reinterpret_cast<void *(*)()>(dlsym(RTLD_MAIN_ONLY, "_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager11GetInstanceEv"));
    auto storage = reinterpret_cast<void *(*)(void *, int)>(dlsym(RTLD_MAIN_ONLY, "_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager18GetDictStorageBaseE12e_dictTypeID"));
    auto save = reinterpret_cast<bool (*)(void *)>(dlsym(RTLD_MAIN_ONLY, "_ZN9t_usrZone11UszDictSaveEv"));
    void *dictManager = manager ? manager() : nullptr;
    void *zone = dictManager && storage ? storage(dictManager, userZoneType) : nullptr;
    return zone && save && save(zone) &&
        [StatisticsWriter waitUntilIdleBeforeDate:[NSDate dateWithTimeIntervalSinceNow:2]] && !StatisticsSaveFailed.load();
}
static void DeactivateAndSaveStatistics(id self,SEL selector,id sender) {
    ((void(*)(id,SEL,id))OriginalDeactivateServer)(self,selector,sender);
    QueueLocalStatistics();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{QueueLocalStatistics();});
}
#endif

static NSString *OfflineInputSourceName(id object, SEL selector) {
    TISInputSourceRef source=TISCopyCurrentKeyboardInputSource();
    if (!source) return @"";
    CFStringRef raw=(CFStringRef)TISGetInputSourceProperty(source,kTISPropertyInputSourceID);
    NSString *identifier=raw?[(__bridge NSString *)raw copy]:@"";
    CFRelease(source);
    // The private checker expects this fixed name; identify the isolated source by ID before returning its marker.
    return [identifier isEqualToString:HAOGOU_INPUT_SOURCE]?@"搜狗拼音":identifier;
}

static NSMenu *OfflineInputMenu(id object, SEL selector) {
    NSMenu *menu=((NSMenu *(*)(id,SEL))OriginalInputMenu)(object,selector);
    NSMenu *visible=[menu copy];
    NSSet *coreActions=[NSSet setWithArray:@[@"itemSwitchJF:",@"itemSwitchQB:",@"itemSwitchEngInput:",@"itemOpenPreference:"]];
    for (NSMenuItem *item in [visible.itemArray copy]) {
        if (item.isSeparatorItem || !item.action || ![coreActions containsObject:NSStringFromSelector(item.action)]) [visible removeItem:item];
    }
#ifndef SG_OFF_PREFERENCES
    [visible addItem:NSMenuItem.separatorItem];
    NSMenuItem *settings=[[NSMenuItem alloc] initWithTitle:@"设置…" action:sel_registerName("SGOffOpenSettings:") keyEquivalent:@""];
    settings.target=object;
    for (NSMenuItem *item in [visible.itemArray copy]) if (item.action==sel_registerName("itemOpenPreference:")) [visible removeItem:item];
    [visible addItem:settings];
    NSMenuItem *statistics=[[NSMenuItem alloc] initWithTitle:@"字数统计…" action:sel_registerName("SGOffOpenStatistics:") keyEquivalent:@""];
    statistics.target=object; [visible addItem:statistics];
#endif
    return visible;
}

static id OfflineSettingGetter(id object, SEL selector, NSString *key) {
    if ([key isEqual:@"keyAppearanceMode"]) return @"2";
    if ([key isEqual:@"keyInputStatSpeedTab"]) return @"0";
    if ([key isEqual:@"keyInputStatStatusItem"]) {
        id value=((id(*)(id,SEL,id))OriginalSettingGetter)(object,selector,key);
        return value?[@([value integerValue] & ~NSInteger(1)) stringValue]:nil;
    }
    if ([key isEqual:@"keySkinEncryptMD5"]) return @"";
    if ([key isEqual:@"keySkinPath"]) {
        NSString *program=NSBundle.mainBundle.bundlePath;
        NSString *outer=program.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        if ([outer.pathExtension isEqual:@"app"]) program=outer;
        return [program stringByAppendingPathComponent:@"Contents/Resources/Skins/搜狗输入法默认皮肤"];
    }
    static NSSet<NSString *> *disabled;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        disabled = [NSSet setWithArray:@[
            @"keyEnableCloudRequest", @"keySpeechSwitch", @"keyHandWritingSwitch",
            @"keyScreenshotSwitch", @"keyOCRSwitch", @"keyPicFaceSwitch",
            @"keyEmojiSwitch", @"keyEnableEmoji", @"keyEnableTextFace",
            @"keyEnableEventMonitor", @"keyShopStatusItem", @"keySpeechStatusItem",
            @"keyPicFaceStatusItem",
            @"skinRecommendMode", @"keyTranslateInEIM",
            @"keyEnableSyncUserDictWithOtherDevice", @"keyEnableSyncUserMobileDict",
            @"keyEnableSyncUserConfigWithOtherMac", @"keyEnableSyncInputStatisticsWithOtherMac",
            @"keyEnableContactFunction", @"keyEnablePhoneCandidate", @"keyHasContactAuthorization"
        ]];
    });
    if ([disabled containsObject:key]) return @"0";
    return ((id (*)(id, SEL, id))OriginalSettingGetter)(object, selector, key);
}

__attribute__((constructor)) static void InstallOfflineProtection(void) {
    @autoreleasepool {
        struct passwd *owner = getpwuid(getuid());
        if (!owner || !owner->pw_dir) _exit(70);
        NSString *home = [NSString stringWithUTF8String:owner->pw_dir];
#ifdef HAOGOU_TEST_SANDBOX
        NSString *dataRoot=[home stringByAppendingPathComponent:@"Library/Application Support/" HAOGOU_TEST_NAMESPACE];
#else
        NSString *dataRoot=[home stringByAppendingPathComponent:@"Library/Application Support/HaoGouInput"];
#endif
        if (![NSFileManager.defaultManager createDirectoryAtPath:dataRoot withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil]) _exit(79);
#ifdef SG_OFF_PREFERENCES
        int operationGate=HaoGouOpenBackupOperationLock(dataRoot.fileSystemRepresentation,0);
        if (operationGate<0) _exit(79);
#endif
        DataAccessDescriptor=HaoGouOpenDataLock(dataRoot.fileSystemRepresentation,0);
#ifdef SG_OFF_PREFERENCES
        close(operationGate);
#endif
        if (DataAccessDescriptor<0) _exit(79);
        NSString *support = [home stringByAppendingPathComponent:@"Library/Application Support/Sogou"];
        NSString *appData = [home stringByAppendingPathComponent:@"Library/Application Support/com.sogou.inputmethod.sogou"];
        NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences/com.sogou"];
        NSString *contacts = [home stringByAppendingPathComponent:@"Library/Application Support/AddressBook"];
        NSString *launchAgents=[home stringByAppendingPathComponent:@"Library/LaunchAgents"];
        NSString *program=NSBundle.mainBundle.bundlePath;
        NSString *outer=program.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        if ([outer.pathExtension isEqualToString:@"app"]) program=outer;
        HostProgramInfo=[[NSBundle bundleWithPath:program].infoDictionary copy];
        Method fileReader=class_getClassMethod(NSDictionary.class,@selector(dictionaryWithContentsOfFile:));
        if (!HostProgramInfo || !fileReader || strcmp(method_getTypeEncoding(fileReader),"@24@0:8@16")!=0) _exit(77);
        OriginalDictionaryFileReader=method_getImplementation(fileReader);
        class_replaceMethod(object_getClass(NSDictionary.class),@selector(dictionaryWithContentsOfFile:),(IMP)LocalProgramInfo,method_getTypeEncoding(fileReader));
        NSString *profile = [NSString stringWithFormat:
            @"(version 1)(allow default)(deny network*)"
             "(deny file-write* (subpath \"%@\"))"
             "(deny file-write* (subpath \"%@\") (subpath \"/Library/LaunchAgents\"))"
             "(deny process-exec (literal \"/bin/launchctl\"))"
             "(deny file-read* file-write* (subpath \"%@\") (subpath \"%@\"))"
             "(deny file-read* file-write* (subpath \"%@\"))"
             "(deny file-write* (subpath \"/Library/Input Methods/SogouInput.app\")"
             " (regex #\"^%@.*\")"
             " (subpath \"/Library/LaunchAgents/com.sogou.SogouServices.plist\")"
             " (subpath \"/Library/LaunchAgents/com.sogou.SogouTaskManager.plist\"))"
             "(deny process-exec (subpath \"/Library/Input Methods/SogouInput.app\"))",
             program, launchAgents, support, appData, contacts, prefs];
#ifdef HAOGOU_TEST_SANDBOX
        profile=HaoGouTestSandboxProfile(profile);
#endif
        char *error = nullptr;
        if (sandbox_init(profile.UTF8String, 0, &error) != 0) {
            if (error) sandbox_free_error(error);
            _exit(70);
        }
#ifdef HAOGOU_TEST_SANDBOX
        HaoGouTestSandboxReady();
#endif
        HaoGouInstallDictionaryImport(dataRoot);
        DisableSystemAddressBook();
#ifdef SG_OFF_PREFERENCES
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".pauseForDataBackup"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            if (!ValidBackupRequest(note) || ![note.userInfo[@"target"] isEqual:@(getpid())]) return;
            BOOL paused=DataAccessDescriptor<0 || HaoGouPrefsPauseForBackup();
            if (paused && DataAccessDescriptor>=0) {
                close(DataAccessDescriptor);
                DataAccessDescriptor=-1;
                // 操作锁跨过选文件和确认面板。即使辅助进程崩溃，内核也会释放它。
                NSTimer *timer=[NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer){
                    int gate=HaoGouOpenBackupOperationLock(dataRoot.fileSystemRepresentation,0);
                    if (gate<0) return;
                    DataAccessDescriptor=HaoGouOpenDataLock(dataRoot.fileSystemRepresentation,0);
                    close(gate);
                    if (DataAccessDescriptor<0) return;
                    [timer invalidate];
                    HaoGouPrefsResumeAfterBackup();
                }];
                [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
            }
            [NSDistributedNotificationCenter.defaultCenter postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".settingsBackupPaused"]
                object:note.userInfo[@"request"] userInfo:@{@"pid":@(getpid()),@"paused":@(paused)} deliverImmediately:YES];
        }];
#else
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".quitForDataBackup"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            NSNumber *target=note.userInfo[@"target"];
            if (!ValidBackupRequest(note) || ![target isKindOfClass:NSNumber.class] || target.intValue!=getpid()) return;
            if (BackupPreparedHelperPID!=[note.userInfo[@"pid"] intValue] || CFAbsoluteTimeGetCurrent()-BackupPreparedAt>10) return;
            TISInputSourceRef source=TISCopyCurrentKeyboardInputSource();
            NSString *identifier=source?(__bridge NSString *)TISGetInputSourceProperty(source,kTISPropertyInputSourceID):nil;
            BOOL inactive=identifier && ![identifier isEqual:HAOGOU_INPUT_SOURCE];
            if (source) CFRelease(source);
            if (!inactive) return;
            [NSApp terminate:nil];
        }];
#endif
        Class settings = objc_getClass("SGInputConfig");
        Method getter = class_getInstanceMethod(settings, sel_registerName("objectForKey:"));
        if (!getter) _exit(71);
        OriginalSettingGetter = method_setImplementation(getter, (IMP)OfflineSettingGetter);
        InstallPhraseNotifications();
        InstallCountOnlyStatusView();
        HaoGouInstallOfflineNetwork();
#ifndef SG_OFF_PREFERENCES
        StatisticsWriter=[[HaoGouStatisticsWriter alloc] initWithCompletion:^(BOOL saved){
            StatisticsSaveFailed.store(!saved);
            [[NSDistributedNotificationCenter defaultCenter] postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".statisticsSaveStatus"] object:nil
                userInfo:@{@"saved":@(saved)} deliverImmediately:YES];
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *notification){
            [StatisticsWriter waitUntilIdleBeforeDate:[NSDate dateWithTimeIntervalSinceNow:2]];
        }];
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".prepareDataBackup"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            NSString *request=note.userInfo[@"request"];
            if (!ValidBackupRequest(note)) return;
            TISInputSourceRef source=TISCopyCurrentKeyboardInputSource();
            NSString *identifier=source?(__bridge NSString *)TISGetInputSourceProperty(source,kTISPropertyInputSourceID):nil;
            BOOL inactive=identifier && ![identifier isEqual:HAOGOU_INPUT_SOURCE];
            if (source) CFRelease(source);
            BOOL saved=NO;
            if (inactive) {
                HaoGouInputCore *core=[HaoGouInputCore attachWithError:nil];
                saved=core && [core saveLearningWithError:nil] && SaveStatisticsForBackup();
            }
            BackupPreparedHelperPID=saved?[note.userInfo[@"pid"] intValue]:0;
            BackupPreparedAt=CFAbsoluteTimeGetCurrent();
            [NSDistributedNotificationCenter.defaultCenter postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".dataBackupPrepared"] object:nil
                userInfo:@{@"request":request,@"saved":@(saved),@"pid":@(getpid())} deliverImmediately:YES];
        }];
        InstallStatisticsPopover();
        Method taskRegistration=class_getInstanceMethod(objc_getClass("SGNotificationListenerManager"),sel_registerName("checkSogouTaskManagerPlist"));
        if (!taskRegistration || strcmp(method_getTypeEncoding(taskRegistration),"v16@0:8")!=0) _exit(76);
        method_setImplementation(taskRegistration,(IMP)NoAuxiliaryTaskRegistration);
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:@"dev.haogou.preferencesOpened" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            if ([note.object isEqual:HAOGOU_SETTINGS_IDENTIFIER] && [note.userInfo[@"request"] isEqual:SettingsRequestID]) SettingsRequestAcknowledged=YES;
        }];
        Class controller=objc_getClass("SogouInputController");
        Method menu=class_getInstanceMethod(controller,sel_registerName("menu"));
        if (!menu) _exit(72);
        OriginalInputMenu=method_setImplementation(menu,(IMP)OfflineInputMenu);
        Method inputSourceName=class_getInstanceMethod(objc_getClass("SGInputSourceSwitch"),sel_registerName("getCurrentInputSourceName"));
        if (!inputSourceName) _exit(73);
        method_setImplementation(inputSourceName,(IMP)OfflineInputSourceName);
        OriginalDeactivateServer=method_setImplementation(class_getInstanceMethod(controller,sel_registerName("deactivateServer:")),(IMP)DeactivateAndSaveStatistics);
        HaoGouInstallInputGuard(controller);
        class_addMethod(controller,sel_registerName("SGOffOpenSettings:"),(IMP)OpenSettingsAction,"v@:@");
        class_addMethod(controller,sel_registerName("SGOffOpenStatistics:"),(IMP)OpenStatisticsAction,"v@:@");
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".requestLocalStatistics"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *notification){QueueLocalStatistics();}];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
            QueueLocalStatistics();
            [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer){
                if ([NSRunningApplication runningApplicationsWithBundleIdentifier:HAOGOU_SETTINGS_IDENTIFIER].count>0) QueueLocalStatistics();
                else {
                    id source=((id(*)(id,SEL))objc_msgSend)((id)objc_getClass("SGInputSourceSwitch"),sel_registerName("sharedInstance"));
                    if (((BOOL(*)(id,SEL))objc_msgSend)(source,sel_registerName("isUsingSogou"))) QueueLocalStatistics();
                }
            }];
        });
#endif
    }
}

@interface BeaconEvent : NSObject
@property(copy) NSString *appKey;
@property(copy) NSString *code;
@property(strong) NSDictionary *params;
@property NSInteger type;
@property BOOL success;
@property BOOL reportAgainAfterOStarNotNull;
+ (instancetype)realTimeEventWithCode:(NSString *)code params:(NSDictionary *)params;
+ (instancetype)realTimeEventWithCode:(NSString *)code appKey:(NSString *)key params:(NSDictionary *)params;
+ (instancetype)normalEventWithCode:(NSString *)code params:(NSDictionary *)params;
+ (instancetype)normalEventWithCode:(NSString *)code appKey:(NSString *)key params:(NSDictionary *)params;
@end

@implementation BeaconEvent
+ (instancetype)realTimeEventWithCode:(NSString *)code params:(NSDictionary *)params { return [self realTimeEventWithCode:code appKey:nil params:params]; }
+ (instancetype)realTimeEventWithCode:(NSString *)code appKey:(NSString *)key params:(NSDictionary *)params {
    BeaconEvent *event = [self new];
    event.code = code;
    event.appKey = key;
    event.params = params;
    return event;
}
+ (instancetype)normalEventWithCode:(NSString *)code params:(NSDictionary *)params { return [self realTimeEventWithCode:code params:params]; }
+ (instancetype)normalEventWithCode:(NSString *)code appKey:(NSString *)key params:(NSDictionary *)params { return [self realTimeEventWithCode:code appKey:key params:params]; }
@end

@interface BeaconReport : NSObject
+ (instancetype)sharedInstance;
- (void)startWithAppkey:(NSString *)key config:(NSDictionary *)config;
- (BOOL)reportEvent:(BeaconEvent *)event;
@end

@implementation BeaconReport
+ (instancetype)sharedInstance {
    static BeaconReport *report;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ report = [self new]; });
    return report;
}
- (void)startWithAppkey:(NSString *)key config:(NSDictionary *)config {}
- (BOOL)reportEvent:(BeaconEvent *)event { return NO; }
@end

@interface SRWebSocket : NSObject
@property(weak) id delegate;
@property BOOL offlineFailureSent;
@property(readonly) NSInteger readyState;
- (instancetype)initWithURLRequest:(NSURLRequest *)request;
- (instancetype)initWithURLRequest:(NSURLRequest *)request protocols:(NSArray *)protocols;
- (instancetype)initWithURL:(NSURL *)url;
- (void)open;
- (void)close;
- (void)closeWithCode:(NSInteger)code reason:(NSString *)reason;
- (void)send:(id)value;
- (void)sendPing:(NSData *)data;
@end

@implementation SRWebSocket
- (instancetype)initWithURLRequest:(NSURLRequest *)request { return [super init]; }
- (instancetype)initWithURLRequest:(NSURLRequest *)request protocols:(NSArray *)protocols { return [super init]; }
- (instancetype)initWithURL:(NSURL *)url { return [super init]; }
- (NSInteger)readyState { return 3; }
- (void)open {
    @synchronized(self) {
        if (self.offlineFailureSent) return;
        self.offlineFailureSent=YES;
    }
    id delegate=self.delegate;
    SEL failure=sel_registerName("webSocket:didFailWithError:");
    if ([delegate respondsToSelector:failure]) {
        NSError *error=[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil];
        ((void(*)(id,SEL,id,id))objc_msgSend)(delegate,failure,self,error);
    }
}
- (void)close {}
- (void)closeWithCode:(NSInteger)code reason:(NSString *)reason {}
- (void)send:(id)value {}
- (void)sendPing:(NSData *)data {}
@end

@interface PLCrashReporter : NSObject
@end
@implementation PLCrashReporter
- (BOOL)enableCrashReporter { return NO; }
- (BOOL)enableCrashReporterAndReturnError:(NSError **)error { return NO; }
- (BOOL)hasPendingCrashReport { return NO; }
@end

@interface PLCrashReporterConfig : NSObject
@end
@implementation PLCrashReporterConfig
@end

@interface PLCrashReport : NSObject
@end
@implementation PLCrashReport
@end

@interface PLCrashReportTextFormatter : NSObject
@end
@implementation PLCrashReportTextFormatter
@end

namespace networkbase {
struct NetworkConfig;
class NetworkClient {
public:
    static std::shared_ptr<NetworkClient> Create(const NetworkConfig &config);
};
class ClipboardService {
public:
    static std::shared_ptr<ClipboardService> Create(std::shared_ptr<NetworkClient> client);
};
std::shared_ptr<NetworkClient> NetworkClient::Create(const NetworkConfig &) { return {}; }
std::shared_ptr<ClipboardService> ClipboardService::Create(std::shared_ptr<NetworkClient>) { return {}; }
}
