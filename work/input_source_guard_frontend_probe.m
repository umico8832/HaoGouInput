#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import "developer_window.h"

static NSString *Directory, *RunID, *Target, *Role, *Prefix;
static TISInputSourceRef OriginalSource;
static NSRunningApplication *OriginalApplication;
static AXUIElementRef OriginalWindow;
static pid_t OwnerPID;
static BOOL Manual;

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
@property NSMutableDictionary *originCheck;
@property NSRunningApplication *outside;
@property BOOL holdsSecureInput;
@property BOOL finished;
@property NSUInteger generation;
@property NSTimeInterval started;
@property NSString *lastSource;
@property NSString *lastText;
@property NSTimeInterval textChanged;
@end

@implementation GuardFrontendClient
- (BOOL)focused {
    return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==getpid() && self.window.isKeyWindow;
}
- (BOOL)releaseSecureInput {
    if (!self.holdsSecureInput) return YES;
    if (DisableSecureEventInput() != noErr) return NO;
    self.holdsSecureInput = NO;
    return YES;
}
- (void)applicationWillTerminate:(NSNotification *)note {
    [self releaseSecureInput];
}
- (void)finish:(NSString *)status {
    if (self.finished) return;
    self.finished=YES;
    self.generation++;
    if ([Role isEqual:@"fixture"] && !Manual && self.report[@"active_context_source"] && !self.report[@"actual_text"]) {
        self.report[@"actual_text"] = self.text.string ?: @"";
        self.report[@"marked_text"] = @(self.text.hasMarkedText);
    }
    self.report[@"status"]=status;
    self.report[@"passed"]=([status isEqual:@"completed"] && [self.report[@"application_switch_verified"] boolValue])?@YES:@NO;
    if ([Role isEqual:@"outside"]) {
        [self releaseSecureInput];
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
        [self recover];
        return;
    }
    if (NSProcessInfo.processInfo.systemUptime>=deadline) { [self finish:@"idle_timed_out"]; return; }
    [self later:0.05 action:^{[self waitForIdle:deadline];}];
}
- (void)observeABC:(NSTimeInterval)deadline next:(void (^)(void))next {
    if (![self focused] || self.window.firstResponder != self.text || ![CurrentSource() isEqual:@"com.apple.keylayout.ABC"]) { [self finish:@"abc_not_preserved"]; return; }
    if (NSProcessInfo.processInfo.systemUptime>=deadline) { next(); return; }
    [self later:0.05 action:^{[self observeABC:deadline next:next];}];
}
- (BOOL)fieldUsesTarget {
    NSTextInputContext *context = self.text.inputContext;
    return [self focused] && self.window.firstResponder == self.text && context != nil &&
        NSTextInputContext.currentInputContext == context && [context.selectedKeyboardInputSource isEqual:Target] &&
        [CurrentSource() isEqual:Target];
}
- (void)typePinyin:(NSUInteger)index {
    if (![self fieldUsesTarget]) { [self finish:@"interrupted_typing"]; return; }
    static const CGKeyCode keys[] = {kVK_ANSI_M, kVK_ANSI_E, kVK_ANSI_I, kVK_ANSI_G, kVK_ANSI_U, kVK_ANSI_O, kVK_Space};
    if (index == sizeof(keys) / sizeof(keys[0])) {
        [self waitFor:^BOOL {
            return ![self fieldUsesTarget] || ([self.text.string isEqual:@"美国"] && !self.text.hasMarkedText);
        } deadline:NSProcessInfo.processInfo.systemUptime+2 next:^{
            if (![self fieldUsesTarget]) { [self finish:@"interrupted_after_typing"]; return; }
            self.report[@"actual_text"] = [self.text.string copy];
            self.report[@"marked_text"] = @(self.text.hasMarkedText);
            self.report[@"restore_chinese_committed"] = @YES;
            self.originCheck[@"same_field_abc_at"] = @(NSProcessInfo.processInfo.systemUptime);
            if (![self select:@"com.apple.keylayout.ABC"]) return;
            [self observeABC:NSProcessInfo.processInfo.systemUptime+1.2 next:^{
                self.report[@"same_field_yielded"] = @YES;
                self.originCheck[@"yield_observed_until"] = @(NSProcessInfo.processInfo.systemUptime);
                [self switchOutside];
            }];
        }];
        return;
    }
    for (NSNumber *down in @[@YES, @NO]) {
        CGEventRef raw = CGEventCreateKeyboardEvent(NULL, keys[index], down.boolValue);
        if (!raw) { [self finish:@"key_creation_failed"]; return; }
        CGEventSetFlags(raw, 0);
        NSEvent *event = [NSEvent eventWithCGEvent:raw];
        CFRelease(raw);
        if (!event) { [self finish:@"key_creation_failed"]; return; }
        [NSApp postEvent:event atStart:NO];
    }
    self.report[@"posted_key_pairs"] = @(index+1);
    [self later:0.12 action:^{ [self typePinyin:index+1]; }];
}
- (void)confirmRestore:(BOOL)returning {
    [self later:0.8 action:^{
        if (![self focused] || ![CurrentSource() isEqual:Target]) { [self finish:@"restore_not_stable"]; return; }
        [self waitFor:^BOOL { return ![self focused] || [self fieldUsesTarget]; }
              deadline:NSProcessInfo.processInfo.systemUptime+2 next:^{
            if (![self fieldUsesTarget]) { [self finish:@"interrupted_after_restore"]; return; }
            if (returning) {
                self.report[@"application_switch_verified"]=@([self.report[@"excluded_abc_preserved"] boolValue]);
                [self recoverWithBackgroundHolder];
                return;
            }
            self.report[@"active_context_source"] = self.text.inputContext.selectedKeyboardInputSource;
            if (self.text.string.length || self.text.hasMarkedText) { [self finish:@"field_not_empty"]; return; }
            [self typePinyin:0];
        }];
    }];
}
- (NSTextView *)replaceField {
    NSTextView *next=[[NSTextView alloc] initWithFrame:self.window.contentView.bounds];
    next.font=[NSFont systemFontOfSize:20];
    self.window.contentView=next;self.text=next;
    [self.window makeFirstResponder:next];
    return next;
}
- (void)holdSecureInput {
    if (![self focused] || EnableSecureEventInput() != noErr) { [self finish:@"secure_input_enable_failed"]; return; }
    self.holdsSecureInput = YES;
    Write(@"outside.json", @{@"status": @"holding_secure_input", @"holder_pid": @(getpid()), @"outside_abc_at": self.report[@"outside_abc_at"], @"excluded_abc_preserved": @YES});
    [self waitFor:^BOOL { return ![self focused] || Read(@"return-focus.json") != nil; }
          deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
        NSRunningApplication *fixture = [NSRunningApplication runningApplicationWithProcessIdentifier:
                                         [Read(@"client-ready.json")[@"fixture_pid"] intValue]];
        NSURL *url = [NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"GuardFixture.app"];
        if (![self focused] || ![fixture.bundleURL.path isEqual:url.path] ||
            ![fixture.bundleIdentifier isEqual:[Prefix stringByAppendingString:@".guardfixture"]]) {
            [self finish:@"fixture_unavailable_for_handoff"]; return;
        }
        NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
        configuration.activates = YES;
        configuration.allowsRunningApplicationSubstitution = NO;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:configuration completionHandler:^(NSRunningApplication *app, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error || app.processIdentifier != fixture.processIdentifier) [self finish:@"fixture_reopen_failed"];
            });
        }];
    }];
    [self waitFor:^BOOL { return Read(@"secure-release.json") != nil; }
          deadline:NSProcessInfo.processInfo.systemUptime+40 next:^{
        BOOL released = [self releaseSecureInput];
        Write(@"secure-released.json", @{@"released": @(released), @"holder_pid": @(getpid())});
        [self finish:released ? @"outside_completed" : @"secure_input_release_failed"];
    }];
}
- (void)recoverWithBackgroundHolder {
    if (![self fieldUsesTarget] || self.outside.terminated) { [self finish:@"secure_fixture_interrupted"]; return; }
    [self replaceField];
    [self waitFor:^BOOL { return ![self focused] || [self fieldUsesTarget]; }
          deadline:NSProcessInfo.processInfo.systemUptime+2 next:^{
        if (![self fieldUsesTarget] || !IsSecureEventInputEnabled()) { [self finish:@"secure_fixture_not_ready"]; return; }
        // 新框取得焦点时 AppKit 可能先切到 ABC。该框自动换回后，须等过 15 秒同框让步期再主动切源。
        NSTimeInterval observedAt = NSProcessInfo.processInfo.systemUptime;
        [self waitFor:^BOOL {
            return ![self fieldUsesTarget] || self.outside.terminated || !IsSecureEventInputEnabled() ||
                   NSProcessInfo.processInfo.systemUptime >= observedAt + 15.5;
        } deadline:observedAt+17 next:^{
            if (![self fieldUsesTarget] || self.outside.terminated || !IsSecureEventInputEnabled() ||
                self.text.string.length || self.text.hasMarkedText) {
                [self finish:@"secure_fixture_interrupted"]; return;
            }
            [self verifyBackgroundRestoreAfter:observedAt];
        }];
    }];
}
- (void)verifyBackgroundRestoreAfter:(NSTimeInterval)observedAt {
    NSMutableDictionary *sample = [@{@"holder_pid": @(self.outside.processIdentifier), @"fixture_pid": @(getpid()),
                                     @"target_observed_at": @(observedAt), @"before_abc": @(NSProcessInfo.processInfo.systemUptime)} mutableCopy];
    self.report[@"background_secure_input"] = sample;
    if (![self select:@"com.apple.keylayout.ABC"]) return;
    [self waitFor:^BOOL { return ![self focused] || [self fieldUsesTarget]; }
          deadline:NSProcessInfo.processInfo.systemUptime+4 next:^{
        if (![self fieldUsesTarget] || self.text.string.length || self.text.hasMarkedText) {
            [self finish:@"secure_restore_interrupted"]; return;
        }
        sample[@"after_restore"] = @(NSProcessInfo.processInfo.systemUptime);
        [self later:0.8 action:^{
            if (![self fieldUsesTarget] || self.text.string.length || self.text.hasMarkedText) {
                [self finish:@"secure_restore_not_stable"]; return;
            }
            sample[@"active_context_source"] = self.text.inputContext.selectedKeyboardInputSource;
            sample[@"client_source"] = CurrentSource();
            if (!IsSecureEventInputEnabled() || self.outside.terminated) { [self finish:@"secure_input_lost"]; return; }
            Write(@"secure-release.json", @{});
            [self waitFor:^BOOL { return Read(@"secure-released.json") != nil; }
                  deadline:NSProcessInfo.processInfo.systemUptime+2 next:^{
                NSDictionary *ack = Read(@"secure-released.json");
                if (![ack[@"released"] boolValue] || ![ack[@"holder_pid"] isEqual:sample[@"holder_pid"]]) {
                    [self finish:@"secure_release_unconfirmed"]; return;
                }
                sample[@"released"] = @YES;
                [self romanField];
            }];
        }];
    }];
}
// 模拟时钟数字框：只允许英文的输入框让系统强制切到 ABC。辅助程序须不退出；离开后到普通新输入框须再次恢复。
- (void)romanField {
    if (![self focused]) { [self finish:@"interrupted_before_roman_field"]; return; }
    NSTextView *roman=[self replaceField];
    roman.inputContext.allowedInputSourceLocales=@[NSAllRomanInputSourcesLocaleIdentifier];
    [roman.inputContext activate];
    [self waitFor:^BOOL {return [CurrentSource() isEqual:@"com.apple.keylayout.ABC"];}
          deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
        self.report[@"roman_field_forced_abc"]=@YES;
        [self watchRoman:NSProcessInfo.processInfo.systemUptime+1.5 seen:[NSMutableArray arrayWithObject:CurrentSource()]];
    }];
}
- (void)watchRoman:(NSTimeInterval)deadline seen:(NSMutableArray *)seen {
    if (![self focused] || self.window.firstResponder != self.text ||
        NSTextInputContext.currentInputContext != self.text.inputContext) {
        [self finish:@"interrupted_in_roman_field"]; return;
    }
    NSString *now = CurrentSource();
    if (![now isEqual:seen.lastObject]) [seen addObject:now];
    if (NSProcessInfo.processInfo.systemUptime < deadline) {
        [self later:0.05 action:^{ [self watchRoman:deadline seen:seen]; }];
        return;
    }
    self.report[@"roman_field_source_changes"] = seen;
    // AppKit 允许框内先换回 HT。模拟受限控件再次要求 ABC，再观察同框让步与离框恢复。
    if ([now isEqual:Target] && ![self select:@"com.apple.keylayout.ABC"]) return;
    [self observeABC:NSProcessInfo.processInfo.systemUptime+0.8 next:^{
        if (self.window.firstResponder != self.text || NSTextInputContext.currentInputContext != self.text.inputContext) {
            [self finish:@"interrupted_in_roman_field"]; return;
        }
        NSMutableDictionary *sample = [@{@"source_before_exit": CurrentSource(), @"fixture_pid": @(getpid()),
                                          @"before_exit": @(NSProcessInfo.processInfo.systemUptime)} mutableCopy];
        self.report[@"roman_field_exit"] = sample;
        [self replaceField];
        [self waitFor:^BOOL { return ![self focused] || [self fieldUsesTarget]; }
              deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
            if (![self fieldUsesTarget]) { [self finish:@"interrupted_after_roman_exit"]; return; }
            sample[@"after_restore"] = @(NSProcessInfo.processInfo.systemUptime);
            [self later:0.8 action:^{
                if (![self fieldUsesTarget]) { [self finish:@"roman_exit_restore_not_stable"]; return; }
                sample[@"client_source"] = CurrentSource();
                sample[@"active_context_source"] = self.text.inputContext.selectedKeyboardInputSource;
                self.report[@"roman_field_exit_restored"] = @YES;
                [self finish:@"completed"];
            }];
        }];
    }];
}
- (void)recover {
    self.originCheck = [@{@"before_initial_abc": @(NSProcessInfo.processInfo.systemUptime), @"fixture_pid": @(getpid())} mutableCopy];
    self.report[@"abc_origin_check"] = self.originCheck;
    if (![self select:@"com.apple.keylayout.ABC"]) return;
    // 此处只观察辅助程序的恢复，不设置 NSTextInputContext 的输入源。
    [self waitFor:^BOOL {return [CurrentSource() isEqual:Target];}
          deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
        if (![self focused]) { [self finish:@"interrupted_during_restore"]; return; }
        self.report[@"source_restored"]=@YES;
        self.report[@"context_source_after_restore"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
        [self confirmRestore:NO];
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
                if (![outside[@"status"] isEqual:@"holding_secure_input"] || ![outside[@"holder_pid"] isEqual:@(app.processIdentifier)] ||
                    ![outside[@"excluded_abc_preserved"] boolValue] || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=app.processIdentifier) {
                    [self finish:@"outside_check_failed_or_interrupted"]; return;
                }
                self.report[@"excluded_abc_preserved"]=@YES;
                self.originCheck[@"holder_pid"] = outside[@"holder_pid"];
                self.originCheck[@"outside_abc_at"] = outside[@"outside_abc_at"];
                self.originCheck[@"before_return"] = @(NSProcessInfo.processInfo.systemUptime);
                Write(@"return-focus.json", @{});
                [self waitFor:^BOOL {
                    pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
                    return (front > 0 && front != getpid() && front != app.processIdentifier) ||
                           ([self focused] && self.window.firstResponder == self.text);
                } deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
                    if (![self focused] || self.window.firstResponder != self.text) {
                        [self finish:@"interrupted_return_focus"]; return;
                    }
                    [self observeOriginalFieldReturn];
                }];
            }];
        });
    }];
}
- (void)observeOriginalFieldReturn {
    [self waitFor:^BOOL { return ![self focused] || [self fieldUsesTarget]; }
          deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
        if (![self fieldUsesTarget]) { [self finish:@"interrupted_original_field"]; return; }
        self.originCheck[@"after_restore"] = @(NSProcessInfo.processInfo.systemUptime);
        [self later:0.8 action:^{
            if (![self fieldUsesTarget]) { [self finish:@"original_field_restore_not_stable"]; return; }
            self.originCheck[@"client_source"] = CurrentSource();
            self.originCheck[@"active_context_source"] = self.text.inputContext.selectedKeyboardInputSource;
            if (![self select:@"com.apple.keylayout.ABC"]) return;
            [self observeABC:NSProcessInfo.processInfo.systemUptime+1.2 next:^{
                self.report[@"return_same_field_yielded"]=@YES;
                [self replaceField];
                [self waitFor:^BOOL {return [CurrentSource() isEqual:Target];}
                      deadline:NSProcessInfo.processInfo.systemUptime+3 next:^{
                    self.report[@"return_source_restored"]=@YES;
                    self.report[@"return_context_source_after_restore"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
                    [self confirmRestore:YES];
                }];
            }];
        }];
    }];
}
// 手动模式不发模拟按键：人按回车开始，客户端切到 ABC，之后由人用实体键盘输入，这里只记录输入源和文字的变化。
// 不让人去点菜单栏，因为本客户端是辅助类应用，点菜单栏会让前台离开测试窗口。
- (void)manualWaitForStart {
    if ([self focused] && [self.text.string containsString:@"\n"] && !self.text.hasMarkedText) {
        self.text.string=@"";
        self.started=NSProcessInfo.processInfo.systemUptime;
        if (![self select:@"com.apple.keylayout.ABC"]) return;
        self.lastSource=@"com.apple.keylayout.ABC";self.lastText=@"";
        self.report[@"abc_seen"]=@YES;self.report[@"abc_seen_at"]=@0;
        [self.report[@"source_timeline"] addObject:@{@"t":@0,@"source":self.lastSource,@"focused":@YES}];
        self.window.title=@"③ 已切到 ABC，等它自动换回……";
        [self manualObserve];
        return;
    }
    [self later:0.05 action:^{[self manualWaitForStart];}];
}
- (void)manualObserve {
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    NSString *source=CurrentSource(),*text=[self.text.string copy];
    BOOL marked=self.text.hasMarkedText;
    NSNumber *elapsed=@(round((now-self.started)*1000)/1000);
    if (![source isEqual:self.lastSource]) {
        self.lastSource=source;
        [self.report[@"source_timeline"] addObject:@{@"t":elapsed,@"source":source,@"focused":@([self focused])}];
        if ([source isEqual:@"com.apple.keylayout.ABC"] && ![self.report[@"abc_seen"] boolValue]) {
            self.report[@"abc_seen"]=@YES;self.report[@"abc_seen_at"]=elapsed;
            self.window.title=@"③ 已切到 ABC，等它自动换回……";
        } else if ([source isEqual:Target] && [self.report[@"abc_seen"] boolValue] && ![self.report[@"source_restored"] boolValue]) {
            self.report[@"source_restored"]=@YES;self.report[@"source_restored_at"]=elapsed;
            self.report[@"context_source_after_restore"]=self.text.inputContext.selectedKeyboardInputSource ?: @"";
            self.window.title=@"④ 已换回。现在用键盘打 meiguo 再按空格";
        }
    }
    if (![text isEqual:self.lastText] || marked!=[self.report[@"marked_text"] boolValue]) {
        self.lastText=text;self.textChanged=now;
        self.report[@"marked_text"]=@(marked);
        if ([self.report[@"text_timeline"] count]<200)
            [self.report[@"text_timeline"] addObject:@{@"t":elapsed,@"text":text,@"marked":@(marked),@"source":source}];
    }
    // 切过 ABC 且已有上屏文字、停止变化 3 秒后结束。
    if ([self.report[@"abc_seen"] boolValue] && text.length && !marked && now-self.textChanged>=3) {
        self.report[@"actual_text"]=text;
        // 人手可能多按一次空格或回车，只去掉首尾空白再比较。
        NSString *committed=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        self.report[@"restore_chinese_committed"]=([self.report[@"source_restored"] boolValue] && [committed isEqual:@"美国"])?@YES:@NO;
        self.window.title=@"完成，正在收尾";
        [self finish:[self.report[@"source_restored"] boolValue]?@"manual_completed":@"manual_no_restore"];
        return;
    }
    [self later:0.05 action:^{[self manualObserve];}];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.report=[@{@"window_opened":@NO,@"posted_key_pairs":@0,@"input_source_selection_attempted":@NO} mutableCopy];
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
            // 进排除应用时可能已是 ABC，先建立 HT，再在这个框里实际切入 ABC。
            if (![self select:Target]) return;
            [self later:0.4 action:^{
                if (![self focused] || self.window.firstResponder != self.text || ![CurrentSource() isEqual:Target]) {
                    [self finish:@"outside_target_not_active"]; return;
                }
                self.report[@"outside_abc_at"] = @(NSProcessInfo.processInfo.systemUptime);
                if (![self select:@"com.apple.keylayout.ABC"]) return;
                [self observeABC:NSProcessInfo.processInfo.systemUptime+1.2 next:^{
                    self.report[@"excluded_abc_preserved"]=@YES;
                    [self holdSecureInput];
                }];
            }];
        } else if (Manual && ![self focused]) {
            // 手动模式下窗口可能抢不到前台，等人点进窗口再开始。
            self.window.title=@"① 点一下这个窗口";
            [self waitFor:^BOOL {return [self focused];} deadline:NSProcessInfo.processInfo.systemUptime+60 next:^{[self startFixture];}];
        } else {
            [self startFixture];
        }
    }];
    [self later:Manual?170:105 action:^{[self finish:@"frontend_timeout"];}];
}
- (void)startFixture {
    if (![self select:Target]) return;
    self.text.inputContext.selectedKeyboardInputSource=Target;
    [self.text.inputContext activate];
    [self waitFor:^BOOL {return [CurrentSource() isEqual:Target];}
          deadline:NSProcessInfo.processInfo.systemUptime+2 next:^{
        Write(@"client-ready.json",@{@"ready":@YES,@"fixture_pid":@(getpid()),@"window_opened":@YES,@"input_source_selection_attempted":@YES});
        [self waitFor:^BOOL {return Read(@"runtime.json")!=nil;}
              deadline:NSProcessInfo.processInfo.systemUptime+8 next:^{
            if (![Read(@"runtime.json")[@"runtime_started"] boolValue]) { [self finish:@"runtime_not_started"]; return; }
            if (Manual) {
                [self.report addEntriesFromDictionary:@{@"manual":@YES,@"source_timeline":[NSMutableArray array],
                                                       @"text_timeline":[NSMutableArray array]}];
                self.window.title=@"② 按回车键开始";
                [self manualWaitForStart];
                return;
            }
            [self waitForIdle:NSProcessInfo.processInfo.systemUptime+65];
        }];
    }];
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
        Manual=[request[@"manual"] boolValue];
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
