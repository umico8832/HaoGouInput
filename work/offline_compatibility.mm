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
#import "input_source_guard_client.h"
#import "data_access_lock.h"
#ifndef SG_OFF_PREFERENCES
#import "input_core_adapter.h"
#endif
#ifdef HAOGOU_TEST_SANDBOX
#import "test_isolation.h"
#endif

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
static void RefreshCountOnlyPopover(id object,SEL selector) {
    id stats=(id)objc_getClass("SGEngineStats");
    NSInteger total=((NSInteger(*)(id,SEL))objc_msgSend)(stats,sel_registerName("totalInput"));
    NSInteger today=((NSInteger(*)(id,SEL,long))objc_msgSend)(stats,sel_registerName("wordCountByDay:"),(long)NSDate.date.timeIntervalSince1970);
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(object,sel_registerName("setAllInputCount:"),total);
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(object,sel_registerName("setTodayInputCount:"),today);
}
static void RefreshCountOnlyStatus(id object,SEL selector) {
    id stats=(id)objc_getClass("SGEngineStats");
    id view=PopoverObject(object,"statView");
    NSInteger today=((NSInteger(*)(id,SEL,long))objc_msgSend)(stats,sel_registerName("wordCountByDay:"),(long)NSDate.date.timeIntervalSince1970);
    NSInteger total=((NSInteger(*)(id,SEL))objc_msgSend)(stats,sel_registerName("totalInput"));
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(view,sel_registerName("updateTodayNumber:"),today);
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(view,sel_registerName("updateAllNumber:"),total);
}
static void CompactStatisticsPopover(id object,SEL selector) {
    ((void(*)(id,SEL))OriginalStatisticsPopoverLoad)(object,selector);
    NSViewController *controller=object;
    NSView *view=controller.view;
    [NSLayoutConstraint deactivateConstraints:view.constraints];
    for (const char *name : {"headImage","headRank","userNameTxt","settingBtn","speedInputTxt"}) {
        NSView *unused=PopoverObject(object,name);
        unused.hidden=YES;
        if ([unused isKindOfClass:NSControl.class]) {[(NSControl *)unused setTarget:nil];[(NSControl *)unused setAction:NULL];}
        [unused removeFromSuperview];
    }
    view.autoresizesSubviews=NO;
    view.frame=NSMakeRect(0,0,308,128);
    controller.preferredContentSize=view.frame.size;
    NSUInteger column=0;
    for (const char *name : {"allInputTxt","todayInputTxt"}) {
        NSView *number=PopoverObject(object,name);
        number.translatesAutoresizingMaskIntoConstraints=YES;
        number.autoresizingMask=NSViewNotSizable;
        number.frame=NSMakeRect(8+154*column++,78,138,28);
        NSMutableDictionary *units=[PopoverObject(number,"otherAttributeDict") mutableCopy];
        units[NSForegroundColorAttributeName]=NSColor.labelColor;
        ((void(*)(id,SEL,id))objc_msgSend)(number,sel_registerName("setOtherAttributeDict:"),units);
    }
    NSArray *titles=@[@"累计输入",@"今日输入"];
    for (NSView *child in [view.subviews copy]) {
        if (![child isKindOfClass:NSTextField.class]) continue;
        if ([[(NSTextField *)child stringValue] isEqualToString:@"输入速度"]) { [child removeFromSuperview];continue; }
        NSUInteger index=[titles indexOfObject:[(NSTextField *)child stringValue]];
        if (index==NSNotFound) continue;
        child.translatesAutoresizingMaskIntoConstraints=YES;
        child.autoresizingMask=NSViewNotSizable;
        child.frame=NSMakeRect(8+154*index,55,138,20);
        [(NSTextField *)child setAlignment:NSTextAlignmentCenter];
        [(NSTextField *)child setTextColor:NSColor.secondaryLabelColor];
    }
    NSControl *button=PopoverObject(object,"inputPanelBtn");
    button.translatesAutoresizingMaskIntoConstraints=YES;
    button.autoresizingMask=NSViewNotSizable;
    button.frame=NSMakeRect(75,14,158,30);
    button.target=object;
    button.action=sel_registerName("openInputStatPanel:");
    button.accessibilityLabel=@"打开输入统计";
    button.accessibilityHelp=@"在设置中查看本地字数统计";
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
static void QueueLocalStatistics(void) {
    Class stats=objc_getClass("SGEngineStats");
    if (!stats) return;
    NSDate *now=NSDate.date;
    NSInteger total=((NSInteger(*)(id,SEL))objc_msgSend)((id)stats,sel_registerName("totalInput"));
    NSInteger today=((NSInteger(*)(id,SEL,long))objc_msgSend)((id)stats,sel_registerName("wordCountByDay:"),(long)now.timeIntervalSince1970);
    if (total<0 || today<0) return;
    id config=((id(*)(id,SEL))objc_msgSend)((id)objc_getClass("SGInputConfig"),sel_registerName("sharedInstance"));
    NSString *prefs=((id(*)(id,SEL))objc_msgSend)(config,sel_registerName("preferencefilePath"));
    NSString *path=[[prefs stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"LocalInputStatistics.plist"];
    if (!path) return;
    NSString *day=HaoGouStatisticsDayKey(now);
    [StatisticsWriter enqueueSnapshot:@{@"total":@(total),@"today":@(today),@"day":day,@"updated":now} toPath:path];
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
            @"keyPicFaceStatusItem", @"keyNotiSwitch",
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
        DataAccessDescriptor=HaoGouOpenDataLock(dataRoot.fileSystemRepresentation,0);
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
        DisableSystemAddressBook();
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".quitForDataBackup"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            NSNumber *target=note.userInfo[@"target"];
            if (!ValidBackupRequest(note) || ![target isKindOfClass:NSNumber.class] || target.intValue!=getpid()) return;
#ifndef SG_OFF_PREFERENCES
            if (BackupPreparedHelperPID!=[note.userInfo[@"pid"] intValue] || CFAbsoluteTimeGetCurrent()-BackupPreparedAt>10) return;
#ifndef HAOGOU_TEST_SANDBOX
            TISInputSourceRef source=TISCopyCurrentKeyboardInputSource();
            NSString *identifier=source?(__bridge NSString *)TISGetInputSourceProperty(source,kTISPropertyInputSourceID):nil;
            BOOL inactive=identifier && ![identifier isEqual:HAOGOU_INPUT_SOURCE];
            if (source) CFRelease(source);
            if (!inactive) return;
#endif
#endif
            [NSApp terminate:nil];
        }];
        Class settings = objc_getClass("SGInputConfig");
        Method getter = class_getInstanceMethod(settings, sel_registerName("objectForKey:"));
        if (!getter) _exit(71);
        OriginalSettingGetter = method_setImplementation(getter, (IMP)OfflineSettingGetter);
        InstallPhraseNotifications();
        InstallCountOnlyStatusView();
        HaoGouInstallOfflineNetwork();
#ifndef SG_OFF_PREFERENCES
        [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){HaoGouResumeInputGuard();}];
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
#ifdef HAOGOU_TEST_SANDBOX
            inactive=YES;
#endif
            BOOL saved=NO;
            if (inactive) {
                HaoGouInputCore *core=[HaoGouInputCore attachWithError:nil];
                saved=core && [core saveLearningWithError:nil];
                QueueLocalStatistics();
                saved=[StatisticsWriter waitUntilIdleBeforeDate:[NSDate dateWithTimeIntervalSinceNow:2]] && saved && !StatisticsSaveFailed.load();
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
