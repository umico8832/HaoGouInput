#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import "developer_window.h"

static TISInputSourceRef OriginalSource;
static NSString *ReportPath;
static NSString *AppPath;
static NSRunningApplication *OriginalApplication;
static AXUIElementRef OriginalWindow;
static NSString *TargetSourceID;
static NSString *TargetBundleID;

static NSString *SourceID(TISInputSourceRef source) {
    if (!source) return @"";
    CFStringRef value=TISGetInputSourceProperty(source,kTISPropertyInputSourceID);
    return value?(__bridge NSString *)value:@"";
}

@interface ProbeDelegate : NSObject<NSApplicationDelegate>
@property(strong) NSWindow *window;
@property(strong) NSTextView *text;
@property(strong) NSMutableDictionary *report;
@property(strong) NSArray<NSDictionary *> *events;
@property NSUInteger position;
@end

@implementation ProbeDelegate
- (void)finish {
    TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
    OSStatus restore=noErr;
    if ([SourceID(current) isEqualToString:TargetSourceID]) restore=TISSelectInputSource(OriginalSource);
    if (current) CFRelease(current);
    current=TISCopyCurrentKeyboardInputSource();
    self.report[@"restore_status"]=@(restore);
    self.report[@"original_source_restored"]=@([SourceID(current) isEqualToString:SourceID(OriginalSource)]);
    if (current) CFRelease(current);
    self.report[@"actual_text"]=self.text.string ?: @"";
    self.report[@"marked_text"]=@(self.text.hasMarkedText);
    self.report[@"text_matches_expected"]=@([self.text.string isEqualToString:@"中国"]);
    self.report[@"passed"]=([self.report[@"status"] isEqualToString:@"completed"] && [self.text.string isEqualToString:@"中国"])?@YES:@NO;
    NSData *data=[NSJSONSerialization dataWithJSONObject:self.report options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:ReportPath atomically:YES];
    HaoGouRestoreDeveloperFocus(OriginalApplication,OriginalWindow,[NSSet setWithObject:@(getpid())]);
    [self.window close];
    [NSApp terminate:nil];
}
- (void)sendNext {
    if (self.position>=self.events.count) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1*NSEC_PER_SEC),dispatch_get_main_queue(),^{[self finish];});
        return;
    }
    TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
    BOOL correct=[SourceID(current) isEqualToString:TargetSourceID];
    if (current) CFRelease(current);
    if (!correct) {
        self.report[@"status"]=@"input source changed; no further test input sent";
        [self finish];
        return;
    }
    if ([NSWorkspace sharedWorkspace].frontmostApplication.processIdentifier!=getpid() || !self.window.isKeyWindow) {
        self.report[@"status"]=@"test window lost focus; no further test input sent";
        [self finish];
        return;
    }
    NSDictionary *item=self.events[self.position++];
    CGKeyCode code=[item[@"keyCode"] unsignedShortValue];
    CGEventRef down=CGEventCreateKeyboardEvent(NULL,code,true);
    CGEventRef up=CGEventCreateKeyboardEvent(NULL,code,false);
    CGEventSetFlags(down,0);
    CGEventSetFlags(up,0);
    CGEventPost(kCGHIDEventTap,down);
    CGEventPost(kCGHIDEventTap,up);
    CFRelease(down);
    CFRelease(up);
    self.report[@"posted_key_pairs"]=@(self.position);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self sendNext];});
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.report=[NSMutableDictionary dictionary];
    self.report[@"original_source"]=SourceID(OriginalSource);
    NSString *namespace=[AppPath stringByDeletingLastPathComponent].lastPathComponent;
    NSString *registered=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Input Methods/HaoGouTest%@.app",namespace]];
    if (![[NSBundle bundleWithPath:registered].bundleIdentifier isEqual:TargetBundleID]) {
        self.report[@"status"]=@"isolated registration copy unavailable";[self finish];return;
    }
    OSStatus registration=TISRegisterInputSource((__bridge CFURLRef)[NSURL fileURLWithPath:registered]);
    self.report[@"registration_status"]=@(registration);
    NSDictionary *bundleFilter=@{(__bridge NSString *)kTISPropertyBundleID:TargetBundleID};
    CFArrayRef bundleSources=TISCreateInputSourceList((__bridge CFDictionaryRef)bundleFilter,true);
    if (bundleSources) {
        for (CFIndex i=0;i<CFArrayGetCount(bundleSources);i++) {
            TISInputSourceRef source=(TISInputSourceRef)CFArrayGetValueAtIndex(bundleSources,i);
            TISEnableInputSource(source);
        }
        CFRelease(bundleSources);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self beginKeyboardTest];});
}
- (void)beginKeyboardTest {
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceID:TargetSourceID};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,true);
    if (!sources || CFArrayGetCount(sources)==0) {
        self.report[@"status"]=@"isolated input source unavailable";
        if (sources) CFRelease(sources);
        [self finish];
        return;
    }
    self.report[@"enable_status"]=@(TISEnableInputSource((TISInputSourceRef)CFArrayGetValueAtIndex(sources,0)));
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(80,80,580,250) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed=NO;
    self.window.title=@"好狗输入法验收";
    self.text=[[NSTextView alloc] initWithFrame:self.window.contentView.bounds];
    self.text.font=[NSFont systemFontOfSize:20];
    self.window.contentView=self.text;
    if (!HaoGouPlaceDeveloperWindow(self.window)) {
        self.report[@"status"]=@"built-in display unavailable";CFRelease(sources);[self finish];return;
    }
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeFirstResponder:self.text];
    self.report[@"window_opened"]=@YES;
    CFRelease(sources);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self selectForKeyboardTest];});
}
- (void)selectForKeyboardTest {
    if ([NSWorkspace sharedWorkspace].frontmostApplication.processIdentifier!=getpid() || !self.window.isKeyWindow) {
        self.report[@"status"]=@"test window lost focus before selection";[self finish];return;
    }
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceID:TargetSourceID};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,false);
    if (!sources || !CFArrayGetCount(sources)) {
        if (sources) CFRelease(sources);
        self.report[@"status"]=@"isolated input source not enabled";[self finish];return;
    }
    TISInputSourceRef target=(TISInputSourceRef)CFArrayGetValueAtIndex(sources,0);
    OSStatus selection=TISSelectInputSource(target);
    self.report[@"selection_status"]=@(selection);
    CFRelease(sources);
    if (selection!=noErr) { self.report[@"status"]=@"selection failed"; [self finish]; return; }
    self.report[@"context_source_before"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
    self.text.inputContext.selectedKeyboardInputSource=TargetSourceID;
    [self.text.inputContext activate];
    self.report[@"context_source_after"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
    self.report[@"status"]=@"completed";
    self.events=@[
        @{@"character":@"z",@"keyCode":@6}, @{@"character":@"h",@"keyCode":@4},
        @{@"character":@"o",@"keyCode":@31}, @{@"character":@"n",@"keyCode":@45},
        @{@"character":@"g",@"keyCode":@5}, @{@"character":@"g",@"keyCode":@5},
        @{@"character":@"u",@"keyCode":@32}, @{@"character":@"o",@"keyCode":@31},
        @{@"character":@" ",@"keyCode":@49}
    ];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{[self sendNext];});
}
@end

int main(int argc,const char **argv) {
    @autoreleasepool {
        if (argc!=5) return 64;
        AppPath=[NSString stringWithUTF8String:argv[1]];
        ReportPath=[NSString stringWithUTF8String:argv[2]];
        TargetBundleID=[NSString stringWithUTF8String:argv[3]];
        TargetSourceID=[NSString stringWithUTF8String:argv[4]];
        NSString *marker=[[AppPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"session.json"];
        NSData *descriptor=[NSData dataWithContentsOfFile:marker];
        if (!descriptor) return 65;
        NSDictionary *session=[NSJSONSerialization JSONObjectWithData:descriptor options:0 error:nil];
        if (![session[@"bundle_identifiers"] containsObject:TargetBundleID] ||
            ![[NSBundle bundleWithPath:AppPath].bundleIdentifier isEqualToString:TargetBundleID] ||
            ![session[@"source_id"] isEqualToString:TargetSourceID] ||
            ![session[@"app"] isEqualToString:AppPath] || ![session[@"foreground"] boolValue] || ![TargetBundleID hasPrefix:@"dev.ht"]) return 65;
        OriginalSource=TISCopyCurrentKeyboardInputSource();
        OriginalApplication=[NSWorkspace sharedWorkspace].frontmostApplication;
        OriginalWindow=HaoGouFocusedWindow(OriginalApplication);
        NSApplication *app=[NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        ProbeDelegate *delegate=[ProbeDelegate new];
        app.delegate=delegate;
        [app run];
        if (OriginalSource) CFRelease(OriginalSource);
        if (OriginalWindow) CFRelease(OriginalWindow);
    }
    return 0;
}
