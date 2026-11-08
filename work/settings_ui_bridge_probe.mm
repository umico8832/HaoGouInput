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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[@{@"level":@"L1",@"personal_data_used":@NO} mutableCopy];
        @try {
            id controller=HaoGouPrefsController();
            Require(controller!=nil,@"native settings controller exists");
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
            Require(entries.count==50 && states.count==50,@"bridge exposes exactly 50 settings");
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
