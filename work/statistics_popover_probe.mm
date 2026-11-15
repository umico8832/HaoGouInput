#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "settings_ui_bridge.h"
#include <dlfcn.h>
#include <initializer_list>

static id Object(id object,const char *name) { return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(name)); }
static void Void(id object,const char *name) { ((void(*)(id,SEL))objc_msgSend)(object,sel_registerName(name)); }
static NSMutableArray *LaunchRequests;
static NSUInteger SpeedReads;
static IMP OriginalSpeedGetter;
static NSInteger ObserveSpeedRead(id object,SEL selector) {
    SpeedReads++;
    return ((NSInteger(*)(id,SEL))OriginalSpeedGetter)(object,selector);
}
static void CaptureSettingsLaunch(id object,SEL selector,NSURL *url,NSWorkspaceOpenConfiguration *configuration,void (^completion)(NSRunningApplication *,NSError *)) {
    if (!LaunchRequests) LaunchRequests=[NSMutableArray array];
    [LaunchRequests addObject:@{@"path":url.path,@"arguments":configuration.arguments ?: @[],@"environment":configuration.environment ?: @{}}];
    if (completion) completion(NSRunningApplication.currentApplication,nil);
}
static void Require(BOOL ok,NSString *reason) { if (!ok) @throw [NSException exceptionWithName:@"PopoverVerificationFailed" reason:reason userInfo:nil]; }
static void CheckCountOnlyStatus(void) {
    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
    id flags=((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),@"keyInputStatStatusItem");
    Require([flags integerValue]==14,@"legacy status flags keep icon and counts, excluding speed");
    NSView *status=[[objc_getClass("SGInputStatusItemView") alloc] initWithFrame:NSMakeRect(0,0,300,24)];
    for (NSInteger value=0;value<16;value++) {
        ((void(*)(id,SEL,NSInteger))objc_msgSend)(status,sel_registerName("updateItemValueWithValue:"),value);
        Require(((NSInteger(*)(id,SEL))objc_msgSend)(status,sel_registerName("statusItemValue"))==(value & ~NSInteger(1)),@"only speed flag removed");
        NSView *speed=Object(status,"speedInputLable");
        Require(!speed.superview || speed.hidden,@"status speed label absent");
        for (const char *name:{"allInputLable","todayInputLable"}) {
            NSInteger bit=strcmp(name,"allInputLable")==0?4:2;
            NSView *label=Object(status,name);
            Require((label.superview==status && !label.hidden)==((value & bit)!=0),@"native count flags preserved");
        }
    }
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(status,sel_registerName("updateSpeedNumber:"),99);
    Require(((NSInteger(*)(id,SEL))objc_msgSend)(status,sel_registerName("speedNumber"))==0,@"speed refresh disabled");
}
static void Preview(NSView *view,NSString *path) {
    [view layoutSubtreeIfNeeded];
    NSBitmapImageRep *source=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:source];
    NSBitmapImageRep *image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:source.pixelsWide pixelsHigh:source.pixelsHigh bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    image.size=source.size;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:image];
    [view.effectiveAppearance performAsCurrentDrawingAppearance:^{
        [NSColor.windowBackgroundColor setFill];NSRectFill(NSMakeRect(0,0,image.size.width,image.size.height));
        [source drawInRect:NSMakeRect(0,0,image.size.width,image.size.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO hints:nil];
    }];
    [NSGraphicsContext restoreGraphicsState];
    [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}
static void Collect(NSView *view,NSMutableArray *rows) {
    NSMutableDictionary *row=[@{@"class":NSStringFromClass(view.class),@"frame":NSStringFromRect(view.frame),@"hidden":@(view.hidden)} mutableCopy];
    if ([view isKindOfClass:NSTextField.class]) row[@"text"]=[(NSTextField *)view stringValue];
    if ([view isKindOfClass:NSButton.class]) row[@"title"]=[(NSButton *)view title];
    if ([view isKindOfClass:NSControl.class]) row[@"action"]=NSStringFromSelector([(NSControl *)view action]) ?: @"";
    [rows addObject:row];
    for (NSView *child in view.subviews) Collect(child,rows);
}
__attribute__((constructor)) static void InspectStatisticsPopover(void) {
    BOOL preferences=getenv("HAOGOU_POPOVER_PREFERENCES")!=NULL;
    if (!preferences) {
        Method launch=class_getInstanceMethod(NSWorkspace.class,@selector(openApplicationAtURL:configuration:completionHandler:));
        method_setImplementation(launch,(IMP)CaptureSettingsLaunch);
        Method speed=class_getInstanceMethod(objc_getClass("SGPyConversionEngine"),sel_registerName("getInputCurrentSpeed"));
        OriginalSpeedGetter=method_setImplementation(speed,(IMP)ObserveSpeedRead);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try {
            NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_POPOVER_REPORT")];
            CheckCountOnlyStatus();
            report[@"status_speed_removed"]=@YES;
            if (preferences) {
                id settings=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
                NSWindow *window=nil;
                for (NSWindow *candidate in NSApp.windows) if ([candidate.identifier isEqual:@"HaoGouSettingsUI"]) window=candidate;
                Require(window!=nil && [window.title isEqual:@"输入统计"],@"new statistics page selected without fallback");
                auto shared=(id<HaoGouSettingsBackend>(*)(void))dlsym(RTLD_DEFAULT,"HaoGouSettingsBackendShared");
                Require(shared!=nullptr,@"statistics backend exists");
                id<HaoGouSettingsBackend> backend=shared();
                [backend refreshStatistics];
                Require([[backend statisticsSnapshot][@"daily"] isKindOfClass:NSDictionary.class],@"statistics snapshot reaches new settings");
                NSSplitViewController *split=(NSSplitViewController *)window.contentViewController;
                Require([split isKindOfClass:NSSplitViewController.class] && split.splitViewItems.lastObject.viewController.view.window==window,@"SwiftUI content host is attached to new settings");
                for (NSWindow *candidate in NSApp.windows) Require(!candidate.isVisible,@"settings request stays hidden");
                Require(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"settings request preserves focus");
                report[@"selected_page"]=window.title;
                report[@"interface"]=@"new";
                id common=Object(settings,"commonViewViewController");
                NSButton *speed=Object(common,"inputStatSpeedButton");
                Require(speed.hidden && !speed.enabled,@"speed preference removed");
                report[@"speed_preference_removed"]=@YES;
                report[@"passed"]=@YES;
                [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
                return;
            }
            SpeedReads=0;
            pid_t activeBefore=NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
            NSViewController *controller=[[objc_getClass("SGInputStatPopViewController") alloc] initWithNibName:@"SGInputStatPopViewController" bundle:NSBundle.mainBundle];
            NSView *view=controller.view;
            NSArray *numbers=@[Object(controller,"allInputTxt"),Object(controller,"todayInputTxt")];
            ((void(*)(id,SEL,long))objc_msgSend)(controller,sel_registerName("setAllInputCount:"),12345);
            ((void(*)(id,SEL,long))objc_msgSend)(controller,sel_registerName("setTodayInputCount:"),678);
            Require(NSEqualSizes(view.frame.size,NSMakeSize(308,128)),@"compact size");
            Require(NSEqualSizes(controller.preferredContentSize,view.frame.size),@"preferred popover size");
            for (const char *name : {"headImage","headRank","userNameTxt","settingBtn","speedInputTxt"}) {
                NSView *removed=Object(controller,name);
                Require(!removed.superview || removed.hidden,@"account and gear removed");
            }
            for (NSView *number in numbers) Require(number.superview==view && NSContainsRect(view.bounds,number.frame),@"original numeric view preserved within bounds");
            Require(fabs(NSMidX([numbers[0] frame])+NSMidX([numbers[1] frame])-NSWidth(view.bounds))<.5,@"two columns balanced");
            NSControl *button=Object(controller,"inputPanelBtn");
            Require(fabs(NSMidX(button.frame)-NSMidX(view.bounds))<.5,@"button centered");
            Require(button.target==controller && button.action==sel_registerName("openInputStatPanel:"),@"button target");
            for (NSString *appearance in @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]) {
                view.appearance=[NSAppearance appearanceNamed:appearance];
                Preview(view,[path stringByAppendingFormat:@"-%@.png",appearance]);
            }
            for (NSUInteger refresh=0;refresh<3;refresh++) Void(controller,"reloadData");
            id stats=(id)objc_getClass("SGEngineStats");
            NSInteger total=((NSInteger(*)(id,SEL))objc_msgSend)(stats,sel_registerName("totalInput"));
            NSInteger today=((NSInteger(*)(id,SEL,long))objc_msgSend)(stats,sel_registerName("wordCountByDay:"),(long)NSDate.date.timeIntervalSince1970);
            NSArray *actual=@[Object(numbers[0],"numTitle"),Object(numbers[1],"numTitle")];
            ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("setAllInputCount:"),total);
            ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("setTodayInputCount:"),today);
            Require([actual isEqual:@[Object(numbers[0],"numTitle"),Object(numbers[1],"numTitle")]],@"refresh matches native count formatting");
            NSView *desktop=[[objc_getClass("SGInputStatStatusView") alloc] initWithFrame:NSMakeRect(0,0,200,24)];
            id conversion=Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine");
            id engine=Object(conversion,"pyEngine");
            Require(((NSInteger(*)(id,SEL))objc_msgSend)(engine,sel_registerName("getInputCurrentSpeed"))==0,@"native initialization speed getter disabled");
            SpeedReads=0;
            Void(desktop,"updateNumbers");
            Void(controller,"reloadData");
            Require(SpeedReads==0,@"popover and desktop refresh never request speed");
            Require(Object(controller,"allInputTxt")==numbers[0] && Object(controller,"todayInputTxt")==numbers[1],@"refresh retains numeric controls");
            Require(view.subviews.count==5 && NSEqualSizes(view.frame.size,NSMakeSize(308,128)),@"refresh preserves two-column layout");
            for (NSView *child in view.subviews) if ([child isKindOfClass:NSTextField.class]) Require(![[(NSTextField *)child stringValue] containsString:@"速度"],@"speed title removed");
            [button sendAction:button.action to:button.target];
            Void(controller,"openInputStatPre");
            Require(LaunchRequests.count==2,@"button and legacy shortcut both launch settings");
            report[@"launch_requests"]=LaunchRequests;
            report[@"foreground_preserved"]=@(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==activeBefore);
            report[@"native_numeric_controls_preserved"]=@YES;
            report[@"native_reload_passed"]=@YES;
            report[@"account_and_gear_removed"]=@YES;
            report[@"speed_removed"]=@YES;
            report[@"speed_reads"]=@(SpeedReads);
            [view layoutSubtreeIfNeeded];
            NSMutableArray *rows=[NSMutableArray array];Collect(view,rows);
            report[@"views"]=rows;
            NSMutableDictionary *outlets=[NSMutableDictionary dictionary];
            for (NSString *name in @[@"headImage",@"headRank",@"userNameTxt",@"allInputTxt",@"todayInputTxt",@"speedInputTxt",@"inputPanelBtn",@"settingBtn"]) {
                id value=Object(controller,name.UTF8String);
                outlets[name]=value?NSStringFromClass([value class]):@"nil";
            }
            report[@"outlets"]=outlets;
            report[@"passed"]=@YES;
        } @catch(NSException *exception) {report[@"passed"]=@NO;report[@"error"]=exception.reason ?: @"exception";}
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_POPOVER_REPORT")] atomically:YES];
    });
}
