#import <AppKit/AppKit.h>
#import "developer_window.h"
#import <objc/runtime.h>

static IMP OriginalDirectory;
static void FixtureDirectory(id panel,SEL selector,NSURL *url) {
    NSString *report=NSBundle.mainBundle.infoDictionary[@"HaoGouDevelopmentUIReport"];
    NSURL *fixture=[NSURL fileURLWithPath:[report.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"picker-applications"] isDirectory:YES];
    ((void(*)(id,SEL,id))OriginalDirectory)(panel,selector,fixture);
}

static NSRunningApplication *OriginalApplication;
static AXUIElementRef OriginalWindow;
static void FinishGuardWindow(NSWindow *window,NSMutableDictionary *report) {
    const char *environment=getenv("HAOGOU_GUARD_UI_REPORT");
    NSString *path=environment?[NSString stringWithUTF8String:environment]:NSBundle.mainBundle.infoDictionary[@"HaoGouDevelopmentUIReport"];
    report[@"launch_argument_count"]=@(NSProcessInfo.processInfo.arguments.count);
    report[@"startup_request_environment_present"]=@(getenv("HAOGOU_GUARD_SETTINGS_REQUEST")!=NULL);
    HaoGouRestoreDeveloperFocus(OriginalApplication,OriginalWindow,[NSSet setWithObject:@(getpid())]);
    if (OriginalWindow) {CFRelease(OriginalWindow);OriginalWindow=NULL;}
    [window close];
    [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
    [NSApp terminate:nil];
}
static NSButton *FindAdd(NSView *view) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:@"添加应用…"]) return (NSButton *)view;
    for (NSView *child in view.subviews) {NSButton *button=FindAdd(child);if(button)return button;}
    return nil;
}

static NSTableView *FindApplicationTable(NSView *view) {
    if([view isKindOfClass:NSTableView.class])return (NSTableView *)view;
    for(NSView *child in view.subviews){NSTableView *table=FindApplicationTable(child);if(table)return table;}
    return nil;
}

static NSButton *FindSwitch(NSView *view) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:@"在指定应用中保持使用好狗"]) return (NSButton *)view;
    for (NSView *child in view.subviews) { NSButton *button=FindSwitch(child);if (button) return button; }
    return nil;
}

static void InspectGuardWindow(NSUInteger attempt) {
    NSString *progress=NSBundle.mainBundle.infoDictionary[@"HaoGouDevelopmentUIReport"];
        NSWindow *window=nil;
        for (NSWindow *candidate in NSApp.windows) if ([candidate.title isEqual:@"输入源保持"] && candidate.isVisible) window=candidate;
        if(!window && attempt<45) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{InspectGuardWindow(attempt+1);});return;
        }
        NSButton *toggle=window?FindSwitch(window.contentView):nil;
        NSNumber *display=window.screen.deviceDescription[@"NSScreenNumber"];
        BOOL builtin=display && CGDisplayIsBuiltin(display.unsignedIntValue);
        BOOL passed=window && builtin && toggle && !toggle.enabled && toggle.state==NSControlStateValueOff;
        NSMutableDictionary *report=[@{@"passed":@(passed),@"settings_window_visible":@(window.isVisible),@"built_in_display":@(builtin),
            @"activation_policy_accessory":@(NSApp.activationPolicy==NSApplicationActivationPolicyAccessory),
            @"input_source_selection_performed":@NO,@"keyboard_events_posted":@NO,@"formal_profile_used":@NO} mutableCopy];
        NSString *mode=NSBundle.mainBundle.infoDictionary[@"HaoGouDevelopmentPickerMode"];
        if(mode && window) {
            if([mode isEqual:@"select"]) {
                Method method=class_getInstanceMethod(NSSavePanel.class,@selector(setDirectoryURL:));
                OriginalDirectory=method_setImplementation(method,(IMP)FixtureDirectory);
            }
            NSButton *add=FindAdd(window.contentView);
            @try {[add performClick:nil];}
            @catch(NSException *exception) {
                report[@"passed"]=@NO;report[@"application_picker_exception"]=exception.name;report[@"application_picker_failure"]=exception.reason ?: @"";
                FinishGuardWindow(window,report);return;
            }
            report[@"application_add_clicked"]=@(add!=nil);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                NSWindow *sheet=window.attachedSheet;
                report[@"picker_pid"]=@(getpid());
                report[@"application_picker_visible"]=@(sheet && sheet.isVisible);
                report[@"passed"]=@(passed && sheet && sheet.isVisible);
                if([mode isEqual:@"select"] && [sheet isKindOfClass:NSOpenPanel.class]) {
                    NSOpenPanel *picker=(NSOpenPanel *)sheet;
                    NSString *root=progress.stringByDeletingLastPathComponent;
                    [[NSString stringWithFormat:@"%d",getpid()] writeToFile:[progress stringByAppendingString:@".progress"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                        NSData *data=[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"input-source-guard/configuration.json"]];
                        NSDictionary *configuration=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
                        report[@"application_picker_confirmed"]=@(window.attachedSheet==nil);
                        NSString *identifier=[@"dev." stringByAppendingString:[root.lastPathComponent.lowercaseString stringByAppendingString:@"t.guardfixture"]];
                        report[@"application_added_and_saved"]=@([configuration[@"applications"] isEqual:@[identifier]] && ![configuration[@"enabled"] boolValue]);
                        report[@"application_list_updated"]=@(FindApplicationTable(window.contentView).numberOfRows==1);
                        report[@"passed"]=@([report[@"passed"] boolValue] && [report[@"application_picker_confirmed"] boolValue] && [report[@"application_added_and_saved"] boolValue] && [report[@"application_list_updated"] boolValue]);
                        if(window.attachedSheet)[picker cancel:nil];
                        FinishGuardWindow(window,report);
                    });
                    return;
                }
                if([sheet respondsToSelector:@selector(cancel:)])[(NSSavePanel *)sheet cancel:nil];
                else if(sheet)[window endSheet:sheet returnCode:NSModalResponseCancel];
                FinishGuardWindow(window,report);
            });
        } else FinishGuardWindow(window,report);
 }

__attribute__((constructor)) static void VerifyGuardWindow(void) {
    OriginalApplication=NSWorkspace.sharedWorkspace.frontmostApplication;
    OriginalWindow=HaoGouFocusedWindow(OriginalApplication);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{InspectGuardWindow(0);});
}
