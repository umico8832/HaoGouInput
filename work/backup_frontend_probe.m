#import "developer_window.h"

static NSString *AppPath, *ReportPath, *TargetSource;
static TISInputSourceRef OriginalSource;
static NSRunningApplication *OriginalApplication;
static AXUIElementRef OriginalWindow;

static NSString *SourceID(TISInputSourceRef source) {
    return source ? (__bridge NSString *)TISGetInputSourceProperty(source,kTISPropertyInputSourceID) : @"";
}

@interface BackupFrontend : NSObject<NSApplicationDelegate>
@property(strong) NSWindow *window;
@property(strong) NSTextView *text;
@property(strong) NSMutableDictionary *report;
@property(strong) NSTask *helper;
@property(strong) NSDate *deadline;
@end

@implementation BackupFrontend
- (void)finish:(NSString *)status passed:(id)passed {
    self.report[@"status"]=status;
    self.report[@"passed"]=passed;
    TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
    if ([SourceID(current) isEqual:TargetSource]) TISSelectInputSource(OriginalSource);
    if (current) CFRelease(current);
    [[NSJSONSerialization dataWithJSONObject:self.report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:ReportPath atomically:YES];
    HaoGouRestoreDeveloperFocus(OriginalApplication,OriginalWindow,[NSSet setWithObject:@(getpid())]);
    [self.window close];
    [NSApp terminate:nil];
}
- (BOOL)ownsFocus {
    return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==getpid() && self.window.isKeyWindow;
}
- (void)poll {
    if (!self.helper.running) {
        self.report[@"helper_exit_status"]=@(self.helper.terminationStatus);
        [self finish:self.helper.terminationStatus==0?@"completed":@"failed_backup" passed:@(self.helper.terminationStatus==0)];
        return;
    }
    if (self.deadline.timeIntervalSinceNow<0) {
        [self.helper terminate];
        [self finish:@"failed_backup_timeout" passed:@NO];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self poll];});
}
- (void)export {
    if (![self ownsFocus]) { [self finish:@"pending_focus_changed" passed:NSNull.null];return; }
    TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
    BOOL selected=[SourceID(current) isEqual:TargetSource];
    if (current) CFRelease(current);
    if (!selected) { [self finish:@"pending_system_enablement" passed:NSNull.null];return; }
    self.report[@"test_source_selected"]=@YES;
    self.helper=[NSTask new];
    self.helper.executableURL=[NSURL fileURLWithPath:[AppPath stringByAppendingPathComponent:@"Contents/Helpers/HaoGouBackup.app/Contents/MacOS/HaoGouBackup"]];
    NSError *error=nil;
    if (![self.helper launchAndReturnError:&error]) { [self finish:@"failed_helper_launch" passed:@NO];return; }
    self.deadline=[NSDate dateWithTimeIntervalSinceNow:25];
    [self poll];
}
- (void)select {
    if (![self ownsFocus]) { [self finish:@"pending_focus_changed" passed:NSNull.null];return; }
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)@{(__bridge NSString *)kTISPropertyInputSourceID:TargetSource},false);
    if (!sources || !CFArrayGetCount(sources)) {
        if (sources) CFRelease(sources);
        [self finish:@"pending_system_enablement" passed:NSNull.null];return;
    }
    OSStatus status=TISSelectInputSource((TISInputSourceRef)CFArrayGetValueAtIndex(sources,0));
    CFRelease(sources);
    self.report[@"selection_status"]=@(status);
    if (status!=noErr) { [self finish:@"pending_system_enablement" passed:NSNull.null];return; }
    self.text.inputContext.selectedKeyboardInputSource=TargetSource;
    [self.text.inputContext activate];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{[self export];});
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.report=[@{@"window_opened":@NO,@"test_source_selected":@NO,@"key_events_posted":@NO} mutableCopy];
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,520,160) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed=NO;
    self.window.title=@"好狗备份隔离验收";
    self.window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.text=[[NSTextView alloc] initWithFrame:self.window.contentView.bounds];
    self.window.contentView=self.text;
    if (!HaoGouPlaceDeveloperWindow(self.window)) { [self finish:@"pending_builtin_display" passed:NSNull.null];return; }
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeFirstResponder:self.text];
    self.report[@"window_opened"]=@YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self select];});
}
@end

int main(int argc,const char **argv) {
    @autoreleasepool {
        if (argc!=4) return 64;
        AppPath=[NSString stringWithUTF8String:argv[1]];
        ReportPath=[NSString stringWithUTF8String:argv[2]];
        TargetSource=[NSString stringWithUTF8String:argv[3]];
        NSString *root=[ReportPath stringByDeletingLastPathComponent];
        NSDictionary *session=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"session.json"]] options:0 error:nil];
        NSString *expected=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Input Methods/HaoGouTest%@.app",session[@"namespace"]]];
        if (![session[@"foreground"] boolValue] || ![session[@"ready"] boolValue] || ![session[@"source_id"] isEqual:TargetSource] ||
            ![AppPath isEqual:expected] || ![TargetSource hasPrefix:@"dev.ht"] ||
            ![session[@"bundle_identifiers"] containsObject:[NSBundle bundleWithPath:AppPath].bundleIdentifier]) return 65;
        OriginalSource=TISCopyCurrentKeyboardInputSource();
        OriginalApplication=NSWorkspace.sharedWorkspace.frontmostApplication;
        OriginalWindow=HaoGouFocusedWindow(OriginalApplication);
        NSApplication *app=NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        BackupFrontend *delegate=[BackupFrontend new];app.delegate=delegate;[app run];
        if (OriginalSource) CFRelease(OriginalSource);
        if (OriginalWindow) CFRelease(OriginalWindow);
    }
    return 0;
}
