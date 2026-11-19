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
static NSString *EventMethod, *Transition;
static NSTimeInterval SettleSeconds;
static BOOL ActivateContext;
static NSString *const ExpectedText=@"美国";

@interface KeyboardTextView : NSTextView
@property NSUInteger receivedKeyDowns;
@property BOOL dispatchToContext;
@property NSUInteger contextHandled;
@end
@implementation KeyboardTextView
- (void)keyDown:(NSEvent *)event {
    self.receivedKeyDowns++;
    if (self.dispatchToContext && [self.inputContext handleEvent:event]) { self.contextHandled++;return; }
    [super keyDown:event];
}
@end

static OSStatus PostKey(UInt32 code, UniChar character, BOOL down) {
    EventRef event=NULL;
    OSStatus status=CreateEvent(NULL,kEventClassKeyboard,down?kEventRawKeyDown:kEventRawKeyUp,
        GetCurrentEventTime(),kEventAttributeUserEvent,&event);
    if (status!=noErr) return status;
    UInt32 modifiers=0,keyboardType=LMGetKbdType();
    char macCharacter=(char)character;
    status=SetEventParameter(event,kEventParamKeyCode,typeUInt32,sizeof(code),&code);
    if (status==noErr) status=SetEventParameter(event,kEventParamKeyMacCharCodes,typeChar,sizeof(macCharacter),&macCharacter);
    if (status==noErr) status=SetEventParameter(event,kEventParamKeyModifiers,typeUInt32,sizeof(modifiers),&modifiers);
    if (status==noErr) status=SetEventParameter(event,kEventParamKeyboardType,typeUInt32,sizeof(keyboardType),&keyboardType);
    if (status==noErr) status=SetEventParameter(event,kEventParamKeyUnicodes,typeUnicodeText,sizeof(character),&character);
    if (status==noErr) status=PostEventToQueue(GetMainEventQueue(),event,kEventPriorityStandard);
    ReleaseEvent(event);
    return status;
}

static NSString *SourceID(TISInputSourceRef source) {
    if (!source) return @"";
    CFStringRef value=TISGetInputSourceProperty(source,kTISPropertyInputSourceID);
    return value?(__bridge NSString *)value:@"";
}

@interface ProbeDelegate : NSObject<NSApplicationDelegate>
@property(strong) NSWindow *window;
@property(strong) KeyboardTextView *text;
@property(strong) NSMutableDictionary *report;
@property(strong) NSArray<NSDictionary *> *events;
@property NSUInteger position;
@property BOOL switchedToABC;
@property NSTimeInterval discoveryDeadline;
@property NSUInteger discoveryAttempts;
@end

@implementation ProbeDelegate
- (void)finish {
    TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
    if ([self.report[@"status"] isEqual:@"completed"] &&
        (![SourceID(current) isEqual:TargetSourceID] || !self.window.isKeyWindow ||
         NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid())) {
        self.report[@"status"]=@"interrupted_after_commit";
    }
    OSStatus restore=noErr;
    if ([SourceID(current) isEqualToString:TargetSourceID]) restore=TISSelectInputSource(OriginalSource);
    if (current) CFRelease(current);
    current=TISCopyCurrentKeyboardInputSource();
    self.report[@"restore_status"]=@(restore);
    self.report[@"original_source_restored"]=@([SourceID(current) isEqualToString:SourceID(OriginalSource)]);
    if (current) CFRelease(current);
    self.report[@"actual_text"]=self.text.string ?: @"";
    self.report[@"received_key_downs"]=@(self.text.receivedKeyDowns);
    self.report[@"context_handled"]=@(self.text.contextHandled);
    self.report[@"marked_text"]=@(self.text.hasMarkedText);
    self.report[@"text_matches_expected"]=@([self.text.string isEqualToString:ExpectedText]);
    if ([self.report[@"status"] isEqual:@"completed"] && (![self.text.string isEqual:ExpectedText] || self.text.hasMarkedText)) self.report[@"status"]=@"chinese_commit_failed";
    self.report[@"passed"]=@([self.report[@"status"] isEqual:@"completed"] && !self.text.hasMarkedText);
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
    for (NSNumber *down in @[@YES,@NO]) {
        if ([EventMethod isEqual:@"carbon"]) {
            OSStatus status=PostKey([item[@"keyCode"] unsignedIntValue],[item[@"character"] characterAtIndex:0],down.boolValue);
            [self.report[@"key_post_statuses"] addObject:@(status)];
            if (status!=noErr) { self.report[@"status"]=@"key_post_failed";[self finish];return; }
            continue;
        }
        NSEvent *event;
        if ([EventMethod hasPrefix:@"cg"]) {
            CGEventRef raw=CGEventCreateKeyboardEvent(NULL,[item[@"keyCode"] unsignedShortValue],down.boolValue);
            CGEventSetFlags(raw,0);
            event=[NSEvent eventWithCGEvent:raw];
            CFRelease(raw);
        } else {
            event=[NSEvent keyEventWithType:down.boolValue?NSEventTypeKeyDown:NSEventTypeKeyUp
                location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                windowNumber:self.window.windowNumber context:nil characters:item[@"character"]
                charactersIgnoringModifiers:item[@"character"] isARepeat:NO keyCode:[item[@"keyCode"] unsignedShortValue]];
        }
        self.report[@"event_window_number"]=@(event.windowNumber);
        self.report[@"event_characters"]=event.characters ?: @"";
        [NSApp postEvent:event atStart:NO];
    }
    self.report[@"posted_key_pairs"]=@(self.position);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self sendNext];});
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.report=[NSMutableDictionary dictionary];
    self.report[@"key_post_statuses"]=[NSMutableArray array];
    self.report[@"event_method"]=EventMethod;
    self.report[@"transition"]=Transition;
    self.report[@"settle_seconds"]=@(SettleSeconds);
    self.report[@"activate_context"]=@(ActivateContext);
    self.report[@"original_source"]=SourceID(OriginalSource);
    NSString *namespace=[AppPath stringByDeletingLastPathComponent].lastPathComponent;
    NSString *registered=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Input Methods/HaoGouTest%@.app",namespace]];
    if (![[NSBundle bundleWithPath:registered].bundleIdentifier isEqual:TargetBundleID]) {
        self.report[@"status"]=@"isolated registration copy unavailable";[self finish];return;
    }
    self.report[@"registration_copy_verified"]=@YES;
    self.discoveryDeadline=NSProcessInfo.processInfo.systemUptime+5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self beginKeyboardTest];});
}
- (void)beginKeyboardTest {
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceID:TargetSourceID};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,true);
    if (!sources || CFArrayGetCount(sources)==0) {
        if (sources) CFRelease(sources);
        self.report[@"client_discovery_attempts"]=@(++self.discoveryAttempts);
        if (NSProcessInfo.processInfo.systemUptime<self.discoveryDeadline) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self beginKeyboardTest];});
        } else {
            self.report[@"status"]=@"isolated input source unavailable";
            [self finish];
        }
        return;
    }
    TISInputSourceRef target=(TISInputSourceRef)CFArrayGetValueAtIndex(sources,0);
    BOOL enabled=[(__bridge id)TISGetInputSourceProperty(target,kTISPropertyInputSourceIsEnabled) boolValue];
    BOOL selectable=[(__bridge id)TISGetInputSourceProperty(target,kTISPropertyInputSourceIsSelectCapable) boolValue];
    if (!enabled || !selectable) {
        CFRelease(sources);self.report[@"status"]=@"isolated input source not enabled";[self finish];return;
    }
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(80,80,580,250) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed=NO;
    self.window.title=@"好狗输入法验收";
    self.text=[[KeyboardTextView alloc] initWithFrame:self.window.contentView.bounds];
    self.text.dispatchToContext=[EventMethod hasSuffix:@"context"];
    self.text.font=[NSFont systemFontOfSize:20];
    self.window.contentView=self.text;
    if (!HaoGouPlaceDeveloperWindow(self.window)) {
        self.report[@"status"]=@"built-in display unavailable";CFRelease(sources);[self finish];return;
    }
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeFirstResponder:self.text];
    self.report[@"window_opened"]=@YES;
    self.report[@"target_window_number"]=@(self.window.windowNumber);
    CFRelease(sources);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self selectForKeyboardTest];});
}
- (void)selectForKeyboardTest {
    if ([NSWorkspace sharedWorkspace].frontmostApplication.processIdentifier!=getpid() || !self.window.isKeyWindow) {
        self.report[@"status"]=@"test window lost focus before selection";[self finish];return;
    }
    if ([Transition isEqual:@"client"] && !self.switchedToABC) {
        NSDictionary *abcFilter=@{(__bridge NSString *)kTISPropertyInputSourceID:@"com.apple.keylayout.ABC"};
        CFArrayRef abc=TISCreateInputSourceList((__bridge CFDictionaryRef)abcFilter,false);
        OSStatus status=abc && CFArrayGetCount(abc)?TISSelectInputSource((TISInputSourceRef)CFArrayGetValueAtIndex(abc,0)):paramErr;
        if (abc) CFRelease(abc);
        self.report[@"abc_selection_status"]=@(status);
        if (status!=noErr) { self.report[@"status"]=@"abc selection failed";[self finish];return; }
        self.switchedToABC=YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self selectForKeyboardTest];});
        return;
    }
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceID:TargetSourceID};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,false);
    if (!sources || !CFArrayGetCount(sources)) {
        if (sources) CFRelease(sources);
        self.report[@"status"]=@"isolated input source not enabled";[self finish];return;
    }
    TISInputSourceRef target=(TISInputSourceRef)CFArrayGetValueAtIndex(sources,0);
    NSMutableArray *selectionProperties=[NSMutableArray array];
    for (NSString *identifier in @[TargetBundleID,TargetSourceID]) {
        NSDictionary *identityFilter=@{(__bridge NSString *)kTISPropertyInputSourceID:identifier};
        CFArrayRef rows=TISCreateInputSourceList((__bridge CFDictionaryRef)identityFilter,true);
        if (rows && CFArrayGetCount(rows)) {
            TISInputSourceRef row=(TISInputSourceRef)CFArrayGetValueAtIndex(rows,0);
            [selectionProperties addObject:@{@"id":identifier,
                @"enabled":@([(__bridge id)TISGetInputSourceProperty(row,kTISPropertyInputSourceIsEnabled) boolValue]),
                @"select_capable":@([(__bridge id)TISGetInputSourceProperty(row,kTISPropertyInputSourceIsSelectCapable) boolValue])}];
        }
        if (rows) CFRelease(rows);
    }
    self.report[@"selection_properties"]=selectionProperties;
    OSStatus selection=TISSelectInputSource(target);
    self.report[@"selection_status"]=@(selection);
    CFRelease(sources);
    if (selection!=noErr) { self.report[@"status"]=@"selection failed"; [self finish]; return; }
    self.report[@"context_source_before"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
    if (ActivateContext) {
        self.text.inputContext.selectedKeyboardInputSource=TargetSourceID;
        [self.text.inputContext activate];
    }
    self.report[@"context_source_after"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
    self.report[@"status"]=@"completed";
    self.events=@[
        @{@"character":@"m",@"keyCode":@46}, @{@"character":@"e",@"keyCode":@14},
        @{@"character":@"i",@"keyCode":@34}, @{@"character":@"g",@"keyCode":@5},
        @{@"character":@"u",@"keyCode":@32}, @{@"character":@"o",@"keyCode":@31},
        @{@"character":@" ",@"keyCode":@49}
    ];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(SettleSeconds*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[self sendNext];});
}
@end

int main(int argc,const char **argv) {
    @autoreleasepool {
        if (argc!=9) return 64;
        AppPath=[NSString stringWithUTF8String:argv[1]];
        ReportPath=[NSString stringWithUTF8String:argv[2]];
        TargetBundleID=[NSString stringWithUTF8String:argv[3]];
        TargetSourceID=[NSString stringWithUTF8String:argv[4]];
        EventMethod=[NSString stringWithUTF8String:argv[5]];
        Transition=[NSString stringWithUTF8String:argv[6]];
        SettleSeconds=atof(argv[7]);
        ActivateContext=strcmp(argv[8],"activate")==0;
        if (![@[@"cg",@"appkit",@"cg-context",@"carbon"] containsObject:EventMethod] || ![@[@"direct",@"client"] containsObject:Transition] ||
            SettleSeconds<0 || SettleSeconds>10) return 64;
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
