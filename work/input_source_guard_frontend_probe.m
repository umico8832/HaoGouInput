#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import "developer_window.h"

static NSString *Directory, *RunID, *Target, *Role, *Prefix;
static TISInputSourceRef OriginalSource;
static NSRunningApplication *OriginalApplication;
static AXUIElementRef OriginalWindow;
static pid_t OwnerPID;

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

static NSString *CurrentSource(void) {
    TISInputSourceRef source=TISCopyCurrentKeyboardInputSource();
    CFStringRef value=source?TISGetInputSourceProperty(source,kTISPropertyInputSourceID):NULL;
    NSString *result=value?[(__bridge NSString *)value copy]:@"";
    if (source) CFRelease(source);
    return result;
}

static NSDictionary *Read(NSString *name) {
    NSData *data=[NSData dataWithContentsOfFile:[Directory stringByAppendingPathComponent:name]];
    NSDictionary *value=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    return [value[@"run_id"] isEqual:RunID]?value:nil;
}

static void Write(NSString *name, NSDictionary *value) {
    NSMutableDictionary *report=[value mutableCopy];
    report[@"run_id"]=RunID;
    NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:[Directory stringByAppendingPathComponent:name] atomically:YES];
}

@interface GuardFrontendClient : NSObject<NSApplicationDelegate>
@property NSWindow *window;
@property NSTextView *text;
@property NSMutableDictionary *report;
@property NSRunningApplication *outside;
@property BOOL finished;
@property NSUInteger generation;
@end

@implementation GuardFrontendClient
- (BOOL)focused {
    return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==getpid() && self.window.isKeyWindow;
}
- (void)finish:(NSString *)status {
    if (self.finished) return;
    self.finished=YES;
    self.generation++;
    self.report[@"status"]=status;
    self.report[@"passed"]=([status isEqual:@"completed"] && [self.report[@"restore_chinese_committed"] boolValue] &&
                             [self.report[@"application_switch_verified"] boolValue])?@YES:@NO;
    if ([Role isEqual:@"outside"]) {
        Write(@"outside.json",self.report);
        return;
    }
    if ([self focused] && ([CurrentSource() isEqual:Target] || [CurrentSource() isEqual:@"com.apple.keylayout.ABC"])) {
        if (OriginalSource) TISSelectInputSource(OriginalSource);
    }
    NSMutableSet *owned=[NSMutableSet setWithObject:@(getpid())];
    if (self.outside) [owned addObject:@(self.outside.processIdentifier)];
    HaoGouRestoreDeveloperFocus(OriginalApplication,OriginalWindow,owned);
    [self.outside terminate];
    Write(@"client.json",self.report);
    [self.window orderOut:nil];
    [NSApp terminate:nil];
}
- (void)later:(NSTimeInterval)seconds action:(void (^)(void))action {
    NSUInteger generation=self.generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(seconds*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if (!self.finished && generation==self.generation) action();
    });
}
- (BOOL)select:(NSString *)identifier {
    if (![self focused]) { [self finish:@"interrupted_focus"]; return NO; }
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceID:identifier};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,false);
    self.report[@"input_source_selection_attempted"]=@YES;
    BOOL found=sources && CFArrayGetCount(sources);
    OSStatus status=found?TISSelectInputSource((TISInputSourceRef)CFArrayGetValueAtIndex(sources,0)):paramErr;
    NSMutableArray *attempts=self.report[@"selection_attempts"];
    if (!attempts) { attempts=[NSMutableArray array];self.report[@"selection_attempts"]=attempts; }
    [attempts addObject:@{@"source":identifier,@"source_found":@(found),@"osstatus":@(status),@"current_source":CurrentSource()}];
    self.report[@"selection_osstatus"]=@(status);
    if (sources) CFRelease(sources);
    if (status!=noErr) { [self finish:@"selection_failed"]; return NO; }
    if (![CurrentSource() isEqual:identifier]) { [self finish:@"selection_not_observed"]; return NO; }
    return YES;
}
- (void)waitFor:(BOOL (^)(void))condition deadline:(NSTimeInterval)deadline next:(void (^)(void))next {
    if (condition()) { next(); return; }
    if (NSProcessInfo.processInfo.systemUptime>=deadline) { [self finish:@"observation_timed_out"]; return; }
    [self later:0.05 action:^{[self waitFor:condition deadline:deadline next:next];}];
}
- (void)waitForIdle:(NSTimeInterval)deadline {
    if (![self focused] || ![CurrentSource() isEqual:Target]) { [self finish:@"interrupted_idle"]; return; }
    NSDictionary *idle=Read(@"idle.json");
    if (idle) {
        if (![idle[@"passed"] boolValue]) { [self finish:@"idle_measurement_failed"]; return; }
        [self recover:NO];
        return;
    }
    if (NSProcessInfo.processInfo.systemUptime>=deadline) { [self finish:@"idle_timed_out"]; return; }
    [self later:0.05 action:^{[self waitForIdle:deadline];}];
}
- (void)observeABC:(NSTimeInterval)deadline next:(void (^)(void))next {
    if (![self focused] || ![CurrentSource() isEqual:@"com.apple.keylayout.ABC"]) { [self finish:@"abc_not_preserved"]; return; }
    if (NSProcessInfo.processInfo.systemUptime>=deadline) { next(); return; }
    [self later:0.05 action:^{[self observeABC:deadline next:next];}];
}
- (void)sendKey:(NSUInteger)index returning:(BOOL)returning {
    if (![self focused] || ![CurrentSource() isEqual:Target]) { [self finish:@"interrupted_before_key"]; return; }
    NSArray *codes=@[@46,@14,@34,@5,@32,@31,@49];
    if (index==codes.count) {
        [self later:0.8 action:^{
            if (![self focused] || ![CurrentSource() isEqual:Target]) { [self finish:@"interrupted_after_commit"]; return; }
            self.report[returning?@"return_actual_text":@"actual_text"]=self.text.string;
            self.report[returning?@"return_marked_text":@"marked_text"]=@(self.text.hasMarkedText);
            if (![self.text.string isEqual:@"美国"] || self.text.hasMarkedText) { [self finish:@"chinese_commit_failed"]; return; }
            if (returning) {
                self.report[@"application_switch_verified"]=@([self.report[@"excluded_abc_preserved"] boolValue]);
                [self finish:@"completed"];
            } else {
                self.report[@"restore_chinese_committed"]=@YES;
                if (![self select:@"com.apple.keylayout.ABC"]) return;
                [self observeABC:NSProcessInfo.processInfo.systemUptime+1.2 next:^{
                    self.report[@"same_field_yielded"]=@YES;
                    [self switchOutside];
                }];
            }
        }];
        return;
    }
    // 事件仅进入本进程的主队列，在 AppKit 分发前经过系统文本服务。
    for (NSNumber *down in @[@YES,@NO]) {
        OSStatus status=PostKey([codes[index] unsignedIntValue],[@"meiguo " characterAtIndex:index],down.boolValue);
        [self.report[@"key_post_statuses"] addObject:@(status)];
        if (status!=noErr) { [self finish:@"key_post_failed"];return; }
    }
    self.report[@"posted_key_pairs"]=@([self.report[@"posted_key_pairs"] unsignedIntegerValue]+1);
    [self later:0.12 action:^{[self sendKey:index+1 returning:returning];}];
}
- (void)recover:(BOOL)returning {
    if (![self select:@"com.apple.keylayout.ABC"]) return;
    // 此处只观察辅助程序的恢复，不设置 NSTextInputContext 的输入源。
    [self waitFor:^BOOL {return [CurrentSource() isEqual:Target];}
          deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
        if (![self focused]) { [self finish:@"interrupted_during_restore"]; return; }
        self.report[returning?@"return_source_restored":@"source_restored"]=@YES;
        self.report[returning?@"return_context_source":@"context_source_after_restore"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
        [self later:0.8 action:^{[self sendKey:0 returning:returning];}];
    }];
}
- (void)switchOutside {
    if (![self focused]) { [self finish:@"interrupted_before_application_switch"]; return; }
    NSURL *url=[NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"GuardOutside.app"];
    NSWorkspaceOpenConfiguration *configuration=[NSWorkspaceOpenConfiguration configuration];
    configuration.activates=YES;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:configuration completionHandler:^(NSRunningApplication *app,NSError *error) {
        dispatch_async(dispatch_get_main_queue(),^{
            if (!app || error) { [self finish:@"outside_launch_failed"]; return; }
            self.outside=app;
            [self waitFor:^BOOL {return Read(@"outside.json")!=nil;}
                  deadline:NSProcessInfo.processInfo.systemUptime+5 next:^{
                NSDictionary *outside=Read(@"outside.json");
                if (![outside[@"excluded_abc_preserved"] boolValue] || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=app.processIdentifier) {
                    [self finish:@"outside_check_failed_or_interrupted"]; return;
                }
                self.report[@"excluded_abc_preserved"]=@YES;
                [self.window makeKeyAndOrderFront:nil];
                [NSApp activateIgnoringOtherApps:YES];
                [self.window makeFirstResponder:self.text];
                [self later:0.3 action:^{
                    if (![self select:@"com.apple.keylayout.ABC"]) return;
                    [self observeABC:NSProcessInfo.processInfo.systemUptime+1.2 next:^{
                        self.report[@"return_same_field_yielded"]=@YES;
                        NSTextView *next=[[NSTextView alloc] initWithFrame:self.window.contentView.bounds];
                        next.font=[NSFont systemFontOfSize:20];
                        self.window.contentView=next;self.text=next;
                        [self.window makeFirstResponder:next];
                        [self waitFor:^BOOL {return [CurrentSource() isEqual:Target];}
                              deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
                            self.report[@"return_source_restored"]=@YES;
                            self.report[@"return_context_source_after_restore"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
                            [self later:0.8 action:^{[self sendKey:0 returning:YES];}];
                        }];
                    }];
                }];
            }];
        });
    }];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.report=[@{@"window_opened":@NO,@"posted_key_pairs":@0,@"input_source_selection_attempted":@NO,
                   @"event_route":@"carbon_main_queue",@"key_post_statuses":[NSMutableArray array]} mutableCopy];
    if (!HaoGouDeveloperScreen()) { [self finish:@"pending_builtin_display"]; return; }
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,540,180) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    self.window.title=[Role isEqual:@"fixture"]?@"HT 输入源保持取证":@"HT 排除应用输入框";
    self.text=[[NSTextView alloc] initWithFrame:self.window.contentView.bounds];
    self.text.font=[NSFont systemFontOfSize:20];self.window.contentView=self.text;
    if (!HaoGouPlaceDeveloperWindow(self.window)) { [self finish:@"pending_builtin_display"]; return; }
    [self.window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];[self.window makeFirstResponder:self.text];
    self.report[@"window_opened"]=@YES;
    [self later:0.3 action:^{
        if ([Role isEqual:@"outside"]) {
            if (![self select:@"com.apple.keylayout.ABC"]) return;
            [self observeABC:NSProcessInfo.processInfo.systemUptime+1.2 next:^{
                self.report[@"excluded_abc_preserved"]=@YES;
                [self finish:@"outside_completed"];
            }];
        } else {
            if (![self select:Target]) return;
            self.text.inputContext.selectedKeyboardInputSource=Target;
            [self.text.inputContext activate];
            [self waitFor:^BOOL {return [CurrentSource() isEqual:Target];}
                  deadline:NSProcessInfo.processInfo.systemUptime+2 next:^{
                Write(@"client-ready.json",@{@"ready":@YES,@"window_opened":@YES,@"input_source_selection_attempted":@YES});
                [self waitFor:^BOOL {return Read(@"runtime.json")!=nil;}
                      deadline:NSProcessInfo.processInfo.systemUptime+8 next:^{
                    if (![Read(@"runtime.json")[@"runtime_started"] boolValue]) { [self finish:@"runtime_not_started"]; return; }
                    [self waitForIdle:NSProcessInfo.processInfo.systemUptime+65];
                }];
            }];
        }
    }];
    [self later:105 action:^{[self finish:@"frontend_timeout"];}];
}
@end

int main(void) {
    @autoreleasepool {
        NSDictionary *info=NSBundle.mainBundle.infoDictionary;
        NSString *namespace=info[@"HaoGouFrontendNamespace"];
        if (![namespace isKindOfClass:NSString.class] || namespace.length!=5 || ![namespace hasPrefix:@"HT"]) return 78;
        Prefix=[@"dev." stringByAppendingFormat:@"%@t",namespace.lowercaseString];
        Directory=info[@"HaoGouFrontendDirectory"];Target=info[@"HaoGouGuardTargetSource"];Role=info[@"HaoGouFrontendRole"];
        NSString *expected=[NSHomeDirectory() stringByAppendingFormat:@"/Library/Application Support/%@/guard-frontend",namespace];
        if (![Directory isEqual:expected] || ![Target isEqual:[Prefix stringByAppendingString:@".inputmethod.test.pinyin"]] ||
            ![@[@"fixture",@"outside"] containsObject:Role] ||
            ![NSBundle.mainBundle.bundleIdentifier isEqual:[Prefix stringByAppendingFormat:@".guard%@",Role]]) return 78;
        NSData *data=[NSData dataWithContentsOfFile:[Directory stringByAppendingPathComponent:@"request.json"]];
        NSDictionary *request=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
        RunID=request[@"run_id"];
        OwnerPID=[request[@"owner_pid"] intValue];
        if (![[NSUUID alloc] initWithUUIDString:RunID] || ![request[@"mode"] isEqual:@"runtime"] || ![request[@"test_source"] isEqual:Target] ||
            ![Read(@"preflight.json")[@"accessibility_trusted"] boolValue] || OwnerPID<=1 || kill(OwnerPID,0)!=0) return 78;
        OriginalSource=TISCopyCurrentKeyboardInputSource();
        OriginalApplication=NSWorkspace.sharedWorkspace.frontmostApplication;
        OriginalWindow=HaoGouFocusedWindow(OriginalApplication);
        NSApplication *app=NSApplication.sharedApplication;[app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        GuardFrontendClient *delegate=[GuardFrontendClient new];app.delegate=delegate;
        NSTimer *lease=[NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
            if (kill(OwnerPID,0)!=0) { [delegate finish:@"controller_lease_lost"];[app terminate:nil]; }
        }];
        [app run];[lease invalidate];
        if (OriginalSource) CFRelease(OriginalSource);
        if (OriginalWindow) CFRelease(OriginalWindow);
    }
    return 0;
}
