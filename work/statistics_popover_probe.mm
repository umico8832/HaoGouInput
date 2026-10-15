#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <initializer_list>

static id Object(id object,const char *name) { return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(name)); }
static void Void(id object,const char *name) { ((void(*)(id,SEL))objc_msgSend)(object,sel_registerName(name)); }
static NSMutableArray *LaunchRequests;
static void CaptureSettingsLaunch(id object,SEL selector,NSURL *url,NSWorkspaceOpenConfiguration *configuration,void (^completion)(NSRunningApplication *,NSError *)) {
    if (!LaunchRequests) LaunchRequests=[NSMutableArray array];
    [LaunchRequests addObject:@{@"path":url.path,@"arguments":configuration.arguments ?: @[],@"environment":configuration.environment ?: @{}}];
    if (completion) completion(NSRunningApplication.currentApplication,nil);
}
static void Require(BOOL ok,NSString *reason) { if (!ok) @throw [NSException exceptionWithName:@"PopoverVerificationFailed" reason:reason userInfo:nil]; }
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
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try {
            NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_POPOVER_REPORT")];
            if (preferences) {
                id settings=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
                NSToolbar *toolbar=Object(settings,"m_toolbar");
                Require(toolbar.items.count==4 && [toolbar.selectedItemIdentifier isEqual:[toolbar.items[0] itemIdentifier]],@"statistics page selected");
                report[@"selected_page"]=[toolbar.items[0] label];
                report[@"passed"]=@YES;
                [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
                return;
            }
            pid_t activeBefore=NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
            NSViewController *controller=[[objc_getClass("SGInputStatPopViewController") alloc] initWithNibName:@"SGInputStatPopViewController" bundle:NSBundle.mainBundle];
            NSView *view=controller.view;
            NSArray *numbers=@[Object(controller,"allInputTxt"),Object(controller,"todayInputTxt"),Object(controller,"speedInputTxt")];
            ((void(*)(id,SEL,long))objc_msgSend)(controller,sel_registerName("setAllInputCount:"),12345);
            ((void(*)(id,SEL,long))objc_msgSend)(controller,sel_registerName("setTodayInputCount:"),678);
            Require(NSEqualSizes(view.frame.size,NSMakeSize(308,128)),@"compact size");
            Require(NSEqualSizes(controller.preferredContentSize,view.frame.size),@"preferred popover size");
            for (const char *name : {"headImage","headRank","userNameTxt","settingBtn"}) {
                NSView *removed=Object(controller,name);
                Require(!removed.superview || removed.hidden,@"account and gear removed");
            }
            for (NSView *number in numbers) Require(number.superview==view && NSContainsRect(view.bounds,number.frame),@"original numeric view preserved within bounds");
            NSControl *button=Object(controller,"inputPanelBtn");
            Require(fabs(NSMidX(button.frame)-NSMidX(view.bounds))<.5,@"button centered");
            Require(button.target==controller && button.action==sel_registerName("openInputStatPanel:"),@"button target");
            for (NSString *appearance in @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]) {
                view.appearance=[NSAppearance appearanceNamed:appearance];
                Preview(view,[path stringByAppendingFormat:@"-%@.png",appearance]);
            }
            Void(controller,"reloadData");
            Require(Object(controller,"allInputTxt")==numbers[0] && Object(controller,"todayInputTxt")==numbers[1] && Object(controller,"speedInputTxt")==numbers[2],@"native refresh retains numeric controls");
            Require(view.subviews.count==7 && NSEqualSizes(view.frame.size,NSMakeSize(308,128)),@"native refresh preserves compact layout");
            [button sendAction:button.action to:button.target];
            Void(controller,"openInputStatPre");
            Require(LaunchRequests.count==2,@"button and legacy shortcut both launch settings");
            report[@"launch_requests"]=LaunchRequests;
            report[@"foreground_preserved"]=@(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==activeBefore);
            report[@"native_numeric_controls_preserved"]=@YES;
            report[@"native_reload_passed"]=@YES;
            report[@"account_and_gear_removed"]=@YES;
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
