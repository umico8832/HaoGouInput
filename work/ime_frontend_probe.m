#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

static TISInputSourceRef OriginalSource;
static NSString *ReportPath;
static NSString *AppPath;
static NSRunningApplication *OriginalApplication;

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
    OSStatus restore=TISSelectInputSource(OriginalSource);
    TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
    self.report[@"restore_status"]=@(restore);
    self.report[@"original_source_restored"]=@([SourceID(current) isEqualToString:SourceID(OriginalSource)]);
    if (current) CFRelease(current);
    self.report[@"text"]=self.text.string ?: @"";
    self.report[@"passed"]=@([self.report[@"status"] isEqualToString:@"completed"] && [self.text.string isEqualToString:@"中国"]);
    NSData *data=[NSJSONSerialization dataWithJSONObject:self.report options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:ReportPath atomically:YES];
    [self.window close];
    if (OriginalApplication) [OriginalApplication activateWithOptions:NSApplicationActivateIgnoringOtherApps];
    [NSApp terminate:nil];
}
- (void)sendNext {
    if (self.position>=self.events.count) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1*NSEC_PER_SEC),dispatch_get_main_queue(),^{[self finish];});
        return;
    }
    TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
    BOOL correct=[SourceID(current) isEqualToString:@"dev.haogou.inputmethod.pinyin"];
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
    OSStatus registration=TISRegisterInputSource((__bridge CFURLRef)[NSURL fileURLWithPath:AppPath]);
    self.report[@"registration_status"]=@(registration);
    NSDictionary *bundleFilter=@{(__bridge NSString *)kTISPropertyBundleID:@"dev.haogou.inputmethod"};
    CFArrayRef bundleSources=TISCreateInputSourceList((__bridge CFDictionaryRef)bundleFilter,true);
    if (bundleSources) {
        for (CFIndex i=0;i<CFArrayGetCount(bundleSources);i++) {
            TISInputSourceRef source=(TISInputSourceRef)CFArrayGetValueAtIndex(bundleSources,i);
            TISEnableInputSource(source);
        }
        CFRelease(bundleSources);
    }
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceID:@"dev.haogou.inputmethod.pinyin"};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,true);
    if (!sources || CFArrayGetCount(sources)==0) {
        self.report[@"status"]=@"isolated input source unavailable";
        if (sources) CFRelease(sources);
        [self finish];
        return;
    }
    TISInputSourceRef target=(TISInputSourceRef)CFArrayGetValueAtIndex(sources,0);
    self.report[@"enable_status"]=@(TISEnableInputSource(target));
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(80,80,580,250) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.window.title=@"好狗输入法验收";
    self.text=[[NSTextView alloc] initWithFrame:self.window.contentView.bounds];
    self.text.font=[NSFont systemFontOfSize:20];
    self.window.contentView=self.text;
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeFirstResponder:self.text];
    OSStatus selection=TISSelectInputSource(target);
    self.report[@"selection_status"]=@(selection);
    CFRelease(sources);
    if (selection!=noErr) { self.report[@"status"]=@"selection failed"; [self finish]; return; }
    self.report[@"context_source_before"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
    self.text.inputContext.selectedKeyboardInputSource=@"dev.haogou.inputmethod.pinyin";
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
        if (argc!=3) return 64;
        AppPath=[NSString stringWithUTF8String:argv[1]];
        ReportPath=[NSString stringWithUTF8String:argv[2]];
        OriginalSource=TISCopyCurrentKeyboardInputSource();
        OriginalApplication=[NSWorkspace sharedWorkspace].frontmostApplication;
        NSApplication *app=[NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        ProbeDelegate *delegate=[ProbeDelegate new];
        app.delegate=delegate;
        [app run];
        if (OriginalSource) CFRelease(OriginalSource);
    }
    return 0;
}
