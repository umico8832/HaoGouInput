#import "settings_ui_bridge.h"
#import "preferences_runtime.h"
#import <objc/message.h>
#import <objc/runtime.h>

static NSUInteger NativeOrderingCalls;
static IMP BackgroundOrderWindow;
static void CountNativeOrdering(id window,SEL selector,NSWindowOrderingMode mode,NSInteger relative) {
    NativeOrderingCalls++;
    ((void(*)(id,SEL,NSWindowOrderingMode,NSInteger))BackgroundOrderWindow)(window,selector,mode,relative);
}
static void Require(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:@"SettingsBridgeFailure" reason:reason userInfo:nil];
}
static id IvarObject(id owner,NSString *name) {
    Ivar ivar=owner?class_getInstanceVariable(object_getClass(owner),name.UTF8String):nullptr;
    return ivar?object_getIvar(owner,ivar):nil;
}
static NSWindow *NewWindow(void) {
    for (NSWindow *window in NSApp.windows)
        if ([window.identifier isEqual:@"HaoGouSettingsUI"]) return window;
    return nil;
}
static NSUInteger HostingViews(NSView *view) {
    NSUInteger count=[NSStringFromClass(view.class) containsString:@"NSHostingView"]?1:0;
    for (NSView *child in view.subviews) count+=HostingViews(child);
    return count;
}
static void Reopen(void) {
    ((BOOL(*)(id,SEL,id,BOOL))objc_msgSend)(NSApp.delegate,sel_registerName("applicationShouldHandleReopen:hasVisibleWindows:"),NSApp,NO);
}
static NSArray<NSMenuItem *> *Choices(NSPopUpButton *popup) {
    NSMutableArray *items=[NSMutableArray array];
    for (NSMenuItem *item in popup.itemArray) {
        if (item.hidden || item.separatorItem) continue;
        if (item.hasSubmenu) {
            for (NSMenuItem *child in item.submenu.itemArray)
                if (!child.hidden && !child.separatorItem) [items addObject:child];
        } else [items addObject:item];
    }
    return items;
}
static NSDictionary *CheckState(NSDictionary *entry,HaoGouSettingState *state,id controller) {
    NSString *ownerName=@{@"Common":@"_commonViewViewController",@"KeyPress":@"m_controllerKeyPress",@"Advance":@"m_controllerAdvance"}[entry[@"owner"]];
    id owner=IvarObject(controller,ownerName);
    id control=IvarObject(owner,entry[@"ivar"]);
    BOOL available=[control isKindOfClass:NSControl.class];
    NSMutableDictionary *row=[@{@"key":entry[@"key"],@"owner":entry[@"owner"],@"ivar":entry[@"ivar"],
        @"available":@(state.available),@"enabled":@(state.enabled),@"value":@(state.value),
        @"kind":@(state.kind),@"options":state.options ?: @[],@"native_class":control?NSStringFromClass([control class]):@"missing"} mutableCopy];
    BOOL matches=state && [state.key isEqual:entry[@"key"]] && state.available==available && state.enabled==(available && [control isEnabled]);
    if ([control isKindOfClass:NSPopUpButton.class]) {
        NSPopUpButton *popup=control;
        NSArray *items=Choices(popup);
        NSArray *titles=[items valueForKey:@"title"];
        if ([entry[@"key"] isEqual:@"keyboard.layout"]) {
            NSMutableArray *canonical=[NSMutableArray array];
            NSMutableSet *submenu=[NSMutableSet set];
            for (NSMenuItem *parent in popup.itemArray)
                for (NSMenuItem *child in parent.submenu.itemArray) if (!child.hidden && !child.separatorItem) [submenu addObject:child.title];
            for (NSMenuItem *item in items) if (item.menu!=popup.menu || ![submenu containsObject:item.title]) [canonical addObject:item];
            items=canonical;titles=[items valueForKey:@"title"];
        }
        NSUInteger index=[items indexOfObjectIdenticalTo:popup.selectedItem];
        if (index==NSNotFound && popup.titleOfSelectedItem) index=[titles indexOfObject:popup.titleOfSelectedItem];
        matches&=state.kind==HaoGouSettingKindChoice && [state.options isEqual:titles] && state.value==(index==NSNotFound?-1:(NSInteger)index);
    } else if ([control isKindOfClass:NSMatrix.class]) {
        NSMatrix *matrix=control;
        NSUInteger index=[matrix.cells indexOfObjectIdenticalTo:matrix.selectedCell];
        matches&=state.kind==HaoGouSettingKindChoice && [state.options isEqual:[matrix.cells valueForKey:@"title"]] && state.value==(index==NSNotFound?-1:(NSInteger)index);
    } else if ([control isKindOfClass:NSButton.class]) {
        NSButton *button=control;
        NSInteger type=[[button.cell valueForKey:@"_buttonType"] integerValue];
        BOOL action=type==NSButtonTypeMomentaryPushIn || type==NSButtonTypeMomentaryLight || type==NSButtonTypeMomentaryChange;
        matches&=state.kind==(action?HaoGouSettingKindAction:HaoGouSettingKindToggle) && state.value==(action?0:(button.state==NSControlStateValueOn));
    } else if (available) matches=NO;
    row[@"matches_native"]=@(matches);
    return row;
}
__attribute__((constructor)) static void CheckBridge(void) {
    if (getenv("HAOGOU_LIFECYCLE")) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[@{@"level":@"L1",@"personal_data_used":@NO} mutableCopy];
        @try {
            id controller=HaoGouPrefsController();
            Require(controller!=nil,@"native settings controller exists");
            if (getenv("HAOGOU_KEYBOARD_REGRESSION")) {
                id owner=IvarObject(controller,@"m_controllerKeyPress");
                NSArray *baseline=[HaoGouSettingsBackendShared() settingStates][@"keyboard.layout"].options;
                Require([baseline containsObject:@"ABC"],@"ABC fixture is present");
                for (NSString *title in @[@"ABC",@"美国",@"ABC",@"美国"]) {
                    NSInteger index=[[HaoGouSettingsBackendShared() settingStates][@"keyboard.layout"].options indexOfObject:title];
                    Require(index!=NSNotFound,@"keyboard choice remains present");
                    [HaoGouSettingsBackendShared() setSettingValue:index forKey:@"keyboard.layout"];
                    for (NSUInteger reload=0;reload<=3;reload++) {
                        if (reload) ((void(*)(id,SEL))objc_msgSend)(owner,sel_registerName("reloadPreSet"));
                        HaoGouSettingState *state=[HaoGouSettingsBackendShared() settingStates][@"keyboard.layout"];
                        Require([state.options isEqual:baseline],@"keyboard choices retain their count and order after selection and reload");
                        Require(state.value>=0 && [state.options[state.value] isEqual:title],@"selected keyboard title survives native reload");
                    }
                }
                report[@"keyboard_abc_us_repeated_selection_reload_stable"]=@YES;
            }
            BOOL expectedNew=[NSProcessInfo.processInfo.environment[@"HAOGOU_EXPECT_NEW_SETTINGS"] isEqual:@"1"];
            NSWindow *window=NewWindow();
            Require((window!=nil)==expectedNew,@"startup selects the requested interface");
            if (expectedNew) {
                Require([window.contentViewController isKindOfClass:NSSplitViewController.class],@"new window uses a split view shell");
                Require(HostingViews(window.contentView)>=2,@"sidebar and content host SwiftUI");
                Require(window.level==NSNormalWindowLevel,@"new window uses normal window level");
                [window close];
                Reopen();
                Require(NewWindow()==window,@"reopen reuses the new window");
                report[@"hosting_views"]=@(HostingViews(window.contentView));
            } else {
                Reopen();
                Require(NewWindow()==nil,@"reopen preserves native interface");
            }
            report[@"new_window_created"]=@(expectedNew);
            report[@"reopen_passed"]=@YES;
            Method order=class_getInstanceMethod(NSWindow.class,@selector(orderWindow:relativeTo:));
            BackgroundOrderWindow=method_setImplementation(order,(IMP)CountNativeOrdering);
            @try {
                [IvarObject(controller,@"m_panel") orderWindow:NSWindowAbove relativeTo:0];
            } @finally {
                method_setImplementation(order,BackgroundOrderWindow);
            }
            Require(NativeOrderingCalls==(expectedNew?0:1),@"native panel ordering follows the interface switch");
            report[@"native_panel_ordering_passed"]=@YES;
            NSData *mapping=[NSProcessInfo.processInfo.environment[@"HAOGOU_BRIDGE_ENTRIES"] dataUsingEncoding:NSUTF8StringEncoding];
            NSArray *entries=[NSJSONSerialization JSONObjectWithData:mapping options:0 error:nil];
            NSDictionary *states=[HaoGouSettingsBackendShared() settingStates];
            Require(entries.count==50 && states.count==51,@"bridge exposes 50 native settings and the combined counter toggle");
            NSMutableArray *rows=[NSMutableArray array];
            BOOL matches=YES;
            for (NSDictionary *entry in entries) {
                NSDictionary *row=CheckState(entry,states[entry[@"key"]],controller);
                [rows addObject:row];
                matches&=[row[@"matches_native"] boolValue];
            }
            report[@"settings"]=rows;
            Require(matches,@"each bridge state agrees with its native control");
            for (NSWindow *candidate in NSApp.windows) Require(!candidate.isVisible,@"L1 keeps all windows hidden");
            report[@"all_windows_hidden"]=@YES;
            report[@"passed"]=@YES;
        } @catch (NSException *exception) {
            report[@"passed"]=@NO;
            report[@"error"]=exception.reason ?: exception.name;
        }
        NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];
        [data writeToFile:NSProcessInfo.processInfo.environment[@"HAOGOU_BRIDGE_REPORT"] atomically:YES];
    });
}

#import "settings_ui_bridge.h"
#import "preferences_runtime.h"
#import "settings_semantic_probe.h"
#import "developer_window.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <initializer_list>
#include <cstring>


namespace {
static NSMutableArray *Sheets;
static NSRunningApplication *OriginalFocus;
static AXUIElementRef OriginalFocusedWindow;
static IMP OriginalSheet,OriginalAlert,OriginalPicker;
static IMP OriginalPhraseLoaded;
static IMP OriginalFaultPhraseWrite;
static IMP OriginalLifecycleInit;
static BOOL EarlyOpenDeferred;
static BOOL FaultPhraseWrite(id object,SEL selector,id rows,id path) {
    return !getenv("HAOGOU_LIFECYCLE_FAIL_WRITE") && ((BOOL(*)(id,SEL,id,id))OriginalFaultPhraseWrite)(object,selector,rows,path);
}
static BOOL PhraseLoaded(id object,SEL selector) {
    return !getenv("HAOGOU_LIFECYCLE_FAIL_LOAD") && ((BOOL(*)(id,SEL))OriginalPhraseLoaded)(object,selector);
}
static id Field(id object,const char *name) {
    Ivar ivar=object?class_getInstanceVariable(object_getClass(object),name):nullptr;
    return ivar?object_getIvar(object,ivar):nil;
}
static id Object(id object,const char *selector) {return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(selector));}
static void RequireLifecycle(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:@"SettingsLifecycleFailure" reason:reason userInfo:nil];
}
static void InitWithEarlyReopen(id object,SEL selector) {
    ((void(*)(id,SEL))OriginalLifecycleInit)(object,selector);
    ((BOOL(*)(id,SEL,id,BOOL))objc_msgSend)(NSApp.delegate,sel_registerName("applicationShouldHandleReopen:hasVisibleWindows:"),NSApp,NO);
    EarlyOpenDeferred=YES;
    for (NSWindow *window in NSApp.windows) if ([window.identifier isEqual:@"HaoGouSettingsUI"]) EarlyOpenDeferred=NO;
    RequireLifecycle(EarlyOpenDeferred,@"reopen during native nib initialization must defer the SwiftUI shell");
}
static void Sheet(id self,SEL selector,NSWindow *sheet,NSWindow *parent,id delegate,SEL end,void *context) {
    RequireLifecycle(sheet && [parent.identifier isEqual:@"HaoGouSettingsUI"],@"native action supplies its sheet and SwiftUI parent");
    if (getenv("HAOGOU_LIFECYCLE_PRESENT"))
        ((void(*)(id,SEL,id,id,id,SEL,void *))OriginalSheet)(self,selector,sheet,parent,delegate,end,context);
    [Sheets addObject:@{@"kind":@"native",@"parent":parent.identifier,@"request":@YES,@"attached":@(parent.attachedSheet==sheet && sheet.sheetParent==parent)}];
}
static void Alert(id self,SEL selector,NSWindow *parent,void (^completion)(NSModalResponse)) {
    RequireLifecycle([parent.identifier isEqual:@"HaoGouSettingsUI"],@"confirmation targets the settings host");
    if (getenv("HAOGOU_LIFECYCLE_PRESENT")) ((void(*)(id,SEL,id,id))OriginalAlert)(self,selector,parent,completion);
    else if (completion) completion(NSAlertFirstButtonReturn);
    [Sheets addObject:@{@"kind":@"confirmation",@"parent":parent.identifier,@"request":@YES,@"attached":@(parent.attachedSheet!=nil)}];
}
static void PickerSheet(id self,SEL selector,NSWindow *parent,void (^completion)(NSModalResponse)) {
    RequireLifecycle([parent.identifier isEqual:@"HaoGouSettingsUI"],@"application picker targets the settings host");
    if (getenv("HAOGOU_LIFECYCLE_PRESENT")) ((void(*)(id,SEL,id,id))OriginalPicker)(self,selector,parent,completion);
    else if (completion) completion(NSModalResponseCancel);
    [Sheets addObject:@{@"kind":@"applicationPicker",@"parent":parent.identifier,@"request":@YES,@"attached":@(parent.attachedSheet!=nil)}];
}
extern "C" void HaoGouLifecycleRestoreFocus(void) {
    if (!OriginalFocus) return;
    HaoGouRestoreDeveloperFocus(OriginalFocus,OriginalFocusedWindow,[NSSet setWithObject:@(getpid())]);
    if (OriginalFocusedWindow) {CFRelease(OriginalFocusedWindow);OriginalFocusedWindow=nullptr;}
}
extern "C" void HaoGouLifecycleReload(void) {
    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
    ((void(*)(id,SEL))objc_msgSend)(config,sel_registerName("loadConfig"));
    for (const char *name:{"_commonViewViewController","m_controllerKeyPress","m_controllerAdvance"})
        ((void(*)(id,SEL))objc_msgSend)(Field(HaoGouPrefsController(),name),sel_registerName("reloadPreSet"));
}
extern "C" char *HaoGouLifecycleSnapshot(void) {
    id controller=HaoGouPrefsController(),advanced=Field(controller,"m_controllerAdvance");
    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
    NSDictionary *snapshot=@{@"native_ready":@(controller && advanced && Field(advanced,"m_abbrManager") && Field(advanced,"m_moHuPYManageWin")),@"early_open_deferred":@(EarlyOpenDeferred),
        @"preferences":[NSDictionary dictionaryWithContentsOfFile:Object(config,"preferencefilePath")] ?: @{},@"sheets":Sheets ?: @[]};
    NSData *data=[NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
    return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
}
static void SeedPhrases(NSInteger count) {
    id<HaoGouSettingsBackend> backend=HaoGouSettingsBackendShared();
    RequireLifecycle(![backend deletePhrases:[[backend phraseRows] valueForKey:@"identifier"]],@"reset only this HT phrase fixture");
    id manager=Field(Field(HaoGouPrefsController(),"m_controllerAdvance"),"m_abbrManager");
    NSMutableArray *rows=Field(manager,"m_abbrSetArrayAll");
    for (NSInteger index=0;index<count;index++) {
        NSMutableString *code=[NSMutableString stringWithString:@"htseed"];
        NSInteger value=index;
        do {[code appendFormat:@"%c",(int)('a'+value%26)];value/=26;} while (value);
        NSString *text=count>10?[@"合成短语" stringByPaddingToLength:360 withString:@"合成验收文字" startingAtIndex:0]:@"仅供隔离验收的已有短语";
        NSMutableDictionary *row=[@{@"abbrPy":code,@"abbrPhrase":text,@"pos":@"1",@"isCheck":@"1",@"type":@"add"} mutableCopy];
        [rows addObject:row];((void(*)(id,SEL,id))objc_msgSend)(manager,sel_registerName("addShowAbbrSetArray:"),row);
    }
    ((void(*)(id,SEL))objc_msgSend)(manager,sel_registerName("saveAbbrSetToFile"));
    RequireLifecycle(((BOOL(*)(id,SEL))objc_msgSend)(manager,sel_registerName("haogouPhraseSaveSucceeded")),@"seed through the native phrase writer");
}
__attribute__((constructor)) static void CheckLifecycle(void) {
    if (!getenv("HAOGOU_LIFECYCLE")) return;
    if (getenv("HAOGOU_LIFECYCLE_FOREGROUND")) {
        if (!HaoGouDeveloperScreen()) _exit(77);
        OriginalFocus=NSWorkspace.sharedWorkspace.frontmostApplication;
        OriginalFocusedWindow=HaoGouFocusedWindow(OriginalFocus);
    }
    SeedSettingsPage();Sheets=[NSMutableArray array];
    OriginalPhraseLoaded=method_setImplementation(class_getInstanceMethod(objc_getClass("SGAbbrManager"),sel_registerName("haogouPhraseLoadSucceeded")),(IMP)PhraseLoaded);
    OriginalLifecycleInit=method_setImplementation(class_getInstanceMethod(objc_getClass("SGPreferenceController"),sel_registerName("initLoadPage")),(IMP)InitWithEarlyReopen);
    OriginalFaultPhraseWrite=method_setImplementation(class_getClassMethod(objc_getClass("SGAbbrSync"),sel_registerName("writeAbbrFromArray:toPath:")),(IMP)FaultPhraseWrite);
    OriginalSheet=method_setImplementation(class_getInstanceMethod(NSApplication.class,@selector(beginSheet:modalForWindow:modalDelegate:didEndSelector:contextInfo:)),(IMP)Sheet);
    OriginalAlert=method_setImplementation(class_getInstanceMethod(NSAlert.class,@selector(beginSheetModalForWindow:completionHandler:)),(IMP)Alert);
    OriginalPicker=method_setImplementation(class_getInstanceMethod(NSOpenPanel.class,@selector(beginSheetModalForWindow:completionHandler:)),(IMP)PickerSheet);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSString *prefix=[NSBundle.mainBundle.bundleIdentifier stringByDeletingPathExtension];
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:[prefix stringByAppendingString:@".openLocalPreferences"] object:nil
            userInfo:@{@"tab":@1,@"target":NSBundle.mainBundle.bundleIdentifier} deliverImmediately:YES];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
            if (!getenv("HAOGOU_LIFECYCLE_SEED")) {RunSemanticSettingsProbe(getenv("HAOGOU_LIFECYCLE_PRESENT")?"lifecyclePresentation":"lifecycle");return;}
            NSMutableDictionary *report=[@{@"level":@"L1",@"personal_data_used":@NO} mutableCopy];
            @try {
                SeedPhrases(atoi(getenv("HAOGOU_LIFECYCLE_SEED")));
                report[@"count"]=@([HaoGouSettingsBackendShared() phraseRows].count);report[@"passed"]=@YES;
            } @catch(NSException *exception) {report[@"passed"]=@NO;report[@"error"]=exception.reason ?: exception.name;}
            [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:NSProcessInfo.processInfo.environment[@"HAOGOU_LIFECYCLE_REPORT"] atomically:YES];
        });
    });
}

}
