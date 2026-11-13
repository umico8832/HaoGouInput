#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "local_settings.h"
#import "settings_semantic_probe.h"

static id Object(id receiver,const char *name) { return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(name)); }
static NSUInteger UnscopedStatisticsRequests;
static IMP OriginalPost;
static void Post(id object,SEL selector,NSString *name,id sender) {
    if ([name isEqual:@"dev.haogou.requestLocalStatistics"]) UnscopedStatisticsRequests++;
    ((void(*)(id,SEL,id,id))OriginalPost)(object,selector,name,sender);
}
static void Require(BOOL ok,NSString *reason) { if (!ok) @throw [NSException exceptionWithName:@"WindowVerificationFailed" reason:reason userInfo:nil]; }
static NSPopUpButton *Choice(NSView *root,NSString *identifier) {
    if ([root isKindOfClass:NSPopUpButton.class] && [root.identifier isEqual:identifier]) return (NSPopUpButton *)root;
    for (NSView *view in root.subviews) {NSPopUpButton *choice=Choice(view,identifier);if (choice) return choice;}
    return nil;
}
static void Change(NSPopUpButton *button,NSInteger index) { [button selectItemAtIndex:index];[button sendAction:button.action to:button.target]; }
static NSButton *GuardButton(NSView *root) {
    if ([root isKindOfClass:NSButton.class] && [root.identifier isEqual:@"haogouInputSourceGuard"]) return (NSButton *)root;
    for (NSView *view in root.subviews) { NSButton *button=GuardButton(view);if (button) return button; }
    return nil;
}
static NSUInteger GuardLaunches;
static BOOL DelayGuardCompletion;
static void (^GuardLaunchCompletion)(NSRunningApplication *,NSError *);
static void CaptureGuardLaunch(id object,SEL selector,NSURL *url,NSWorkspaceOpenConfiguration *configuration,void (^completion)(NSRunningApplication *,NSError *)) {
    NSString *host=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    Require([url.path isEqual:[host stringByAppendingPathComponent:@"Contents/Helpers/HaoGouInputGuard.app"]],@"guard launches embedded helper");
    Require([configuration.arguments isEqual:@[@"--settings-test",host.stringByDeletingLastPathComponent]],@"guard settings use isolated session");
    Require(!configuration.activates,@"background guard launch does not activate");
    Require([[NSUUID alloc] initWithUUIDString:configuration.environment[@"HAOGOU_GUARD_SETTINGS_REQUEST"]]!=nil,@"guard launch has unique request");
    GuardLaunches++;
    if (DelayGuardCompletion) GuardLaunchCompletion=[completion copy];
    else if (completion) completion(nil,nil);
}
static void WriteReport(NSDictionary *report) {
    [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_WINDOW_REPORT")] atomically:YES];
}
__attribute__((constructor)) static void VerifySettingsWindow(void) {
    SeedSettingsPage();
    Method post=class_getInstanceMethod(NSDistributedNotificationCenter.class,@selector(postNotificationName:object:));
    OriginalPost=method_getImplementation(post);
    class_replaceMethod(NSDistributedNotificationCenter.class,@selector(postNotificationName:object:),(IMP)Post,method_getTypeEncoding(post));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if (RunSemanticSettingsProbe("window")) return;
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try {
            RequireLegacySettingsWindow();
            id controller=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
            NSWindow *panel=Object(controller,"m_panel");
            Require(panel!=nil,@"settings window exists");
            NSPopUpButton *mode=Choice(panel.contentView,@"haogouWindowMode"),*theme=Choice(panel.contentView,@"haogouCandidateTheme");
            Require(mode && [mode.itemTitles isEqual:@[@"普通窗口",@"置顶"]],@"two window modes");
            Require(panel.titlebarAccessoryViewControllers.count==0,@"no persistent settings row under toolbar");
            Require(theme.superview==mode.superview && fabs(NSMidY(theme.frame)-NSMidY(mode.frame))>=34,@"theme and window mode occupy separate spaced rows");
            NSButton *guard=GuardButton(panel.contentView);
            Require(guard && guard.enabled,@"guard settings entry exists on common page");
            Require(fabs(NSMidY(guard.frame)-NSMidY(mode.frame))>=30,@"guard entry occupies a separate row");
            Method launch=class_getInstanceMethod(NSWorkspace.class,@selector(openApplicationAtURL:configuration:completionHandler:));
            IMP priorLaunch=method_setImplementation(launch,(IMP)CaptureGuardLaunch);
            @try { [guard sendAction:guard.action to:guard.target]; }
            @finally { method_setImplementation(launch,priorLaunch); }
            Require(GuardLaunches==1,@"guard settings action requests exactly one launch");
            report[@"guard_settings_launch_captured"]=@YES;
            report[@"controls_in_common_page"]=@YES;
            Require((panel.styleMask&NSWindowStyleMaskResizable) && (panel.styleMask&NSWindowStyleMaskMiniaturizable),@"ordinary window controls enabled");
            Require([panel standardWindowButton:NSWindowMiniaturizeButton].enabled && [panel standardWindowButton:NSWindowZoomButton].enabled,@"minimize and zoom buttons enabled");
            Require(!panel.hidesOnDeactivate,@"window remains visible when inactive");
            BOOL restart=getenv("HAOGOU_WINDOW_RESTART")!=NULL;
            if (restart) {
                Require(panel.level==NSFloatingWindowLevel && mode.indexOfSelectedItem==1,[NSString stringWithFormat:@"pin survives restart (level %ld, selection %ld)",(long)panel.level,(long)mode.indexOfSelectedItem]);
                Change(mode,0);Require(panel.level==NSNormalWindowLevel,@"normal level restored");
                report[@"window_mode_survived_restart"]=@YES;
            } else {
                Change(mode,1);Require(panel.level==NSFloatingWindowLevel,@"pin mode applied");
                Change(mode,0);Require(panel.level==NSNormalWindowLevel,@"normal mode applied");
                NSString *path=[Object(Object((id)objc_getClass("SGInputConfig"),"sharedInstance"),"preferencefilePath") stringByDeletingLastPathComponent];
                NSString *preferences=[path stringByAppendingPathComponent:@"LocalWindowPreferences.plist"],*backup=[preferences stringByAppendingString:@".failure-test"];
                NSFileManager *files=NSFileManager.defaultManager;NSError *error=nil;
                for (NSNumber *prior in @[@0,@1]) {
                    Change(mode,prior.integerValue);
                    Require([files moveItemAtPath:preferences toPath:backup error:&error],@"prepare window save failure");
                    @try {
                        Require([files createDirectoryAtPath:preferences withIntermediateDirectories:NO attributes:nil error:&error],@"block window preferences destination");
                        Change(mode,1-prior.integerValue);
                        Require(panel.level==(prior.boolValue?NSFloatingWindowLevel:NSNormalWindowLevel) && mode.indexOfSelectedItem==prior.integerValue,@"failed window save preserves previous mode");
                        report[@"window_mode_save_failure_preserves_mode"]=@YES;
                    } @finally {
                        [files removeItemAtPath:preferences error:nil];
                        Require([files moveItemAtPath:backup toPath:preferences error:&error],@"restore window preferences destination");
                    }
                }
                Change(mode,0);
                Change(theme,1);
                Require([[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameAqua],@"settings switches to light");
                Change(theme,0);
                Require([[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua],@"settings switches to dark");
                report[@"two_settings_appearances_applied"]=@YES;
                NSToolbar *toolbar=Object(controller,"m_toolbar");
                NSMutableArray *sizes=[NSMutableArray array];
                for (NSValue *size in @[[NSValue valueWithSize:NSMakeSize(760,360)],[NSValue valueWithSize:NSMakeSize(540,240)]]) {
                    [panel setContentSize:size.sizeValue];
                    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidEndLiveResizeNotification object:panel];
                    for (NSInteger index=0;index<4;index++) {
                        toolbar.selectedItemIdentifier=[toolbar.items[index] itemIdentifier];
                        ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),index);
                        Require((Choice(panel.contentView,@"haogouWindowMode")!=nil)==(index==1) && (Choice(panel.contentView,@"haogouCandidateTheme")!=nil)==(index==1),@"interface controls exist only on common page");
                        Require((GuardButton(panel.contentView)!=nil)==(index==1),@"guard entry exists only on common page");
                        Require(panel.level==NSNormalWindowLevel,@"normal window mode retained across pages");
                        [panel.contentView layoutSubtreeIfNeeded];
                        Require(fabs(panel.contentView.bounds.size.width-size.sizeValue.width)<1 && fabs(panel.contentView.bounds.size.height-size.sizeValue.height)<1,@"manual size retained across pages");
                        Require([panel.contentView isKindOfClass:NSScrollView.class],@"scroll viewport retained");
                        NSScrollView *scroll=(NSScrollView *)panel.contentView;
                        NSView *document=scroll.documentView;
                        Require(document.frame.size.width<=scroll.contentSize.width+.5,[NSString stringWithFormat:@"document fits resized width (page %ld: %g <= %g)",(long)index,document.frame.size.width,scroll.contentSize.width]);
                        for (NSView *child in document.subviews) if (!child.hidden) Require(NSContainsRect(document.bounds,child.frame),@"resized controls within document");
                        [scroll.contentView scrollToPoint:NSZeroPoint];
                        NSButton *footer=nil;
                        for (NSView *child in document.subviews) if ([child isKindOfClass:NSButton.class] && [[(NSButton *)child title] isEqual:@"恢复默认设置"]) footer=(NSButton *)child;
                        if (footer) Require(NSIntersectsRect(scroll.documentVisibleRect,footer.frame),@"footer reachable when window is small");
                        [sizes addObject:@{@"page":@(index),@"width":@(panel.contentView.bounds.size.width),@"height":@(panel.contentView.bounds.size.height)}];
                    }
                }
                report[@"resized_pages"]=sizes;
                report[@"other_pages_have_no_interface_controls"]=@YES;
                Change(mode,1);
            }
            BOOL hidden=YES;
            for (NSWindow *window in NSApp.windows) hidden &= !window.isVisible;
            Require(hidden && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"background only");
            Require(UnscopedStatisticsRequests==0,@"statistics requests stay in the isolated input-source namespace");
            report[@"unscoped_statistics_requests"]=@(UnscopedStatisticsRequests);
            NSToolbar *toolbar=Object(controller,"m_toolbar");
            toolbar.selectedItemIdentifier=[toolbar.items[1] itemIdentifier];
            ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),1);
            Method launchMethod=class_getInstanceMethod(NSWorkspace.class,@selector(openApplicationAtURL:configuration:completionHandler:));
            IMP launchBefore=method_setImplementation(launchMethod,(IMP)CaptureGuardLaunch);
            DelayGuardCompletion=YES;
            @try { NSButton *button=GuardButton(panel.contentView);[button sendAction:button.action to:button.target]; }
            @finally { DelayGuardCompletion=NO;method_setImplementation(launchMethod,launchBefore); }
            Require(GuardLaunchCompletion!=nil,@"delayed launch completion captured");
            toolbar.selectedItemIdentifier=[toolbar.items[2] itemIdentifier];
            ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),2);
            NSView *document=[(NSScrollView *)panel.contentView documentView];
            GuardLaunchCompletion(nil,[NSError errorWithDomain:@"GuardLaunchFixture" code:1 userInfo:nil]);
            GuardLaunchCompletion=nil;
            dispatch_async(dispatch_get_main_queue(),^{
                @try {
                    Require([toolbar.selectedItemIdentifier isEqual:[toolbar.items[2] itemIdentifier]] && [(NSScrollView *)panel.contentView documentView]==document && GuardButton(panel.contentView)==nil,@"delayed launch failure preserves current page");
                    report[@"guard_launch_failure_preserves_page"]=@YES;report[@"passed"]=@YES;
                } @catch(NSException *exception) { report[@"passed"]=@NO;report[@"error"]=exception.reason ?: @"exception"; }
                WriteReport(report);
            });
            report[@"passed"]=@YES;
            return;
        } @catch(NSException *exception) {report[@"passed"]=@NO;report[@"error"]=exception.reason ?: @"exception";}
        WriteReport(report);
    });
}
