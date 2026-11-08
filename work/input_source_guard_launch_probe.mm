#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalWorkspaceLaunch;
static NSString *Request;
static NSString *Source;
static NSString *Root;
static NSUInteger Launches;
static BOOL Acknowledged;
static BOOL CorrectHelper;
static BOOL ParentSandbox;
static id OpenObserver;

static void ObserveLaunch(id object,SEL selector,NSURL *url,NSWorkspaceOpenConfiguration *configuration,void (^completion)(NSRunningApplication *,NSError *)) {
    Launches++;
    CorrectHelper=[url.path isEqual:[Root stringByAppendingPathComponent:@"HaoGouInput.app/Contents/Helpers/HaoGouInputGuard.app"]];
    Request=configuration.environment[@"HAOGOU_GUARD_SETTINGS_REQUEST"];
    ((void(*)(id,SEL,id,id,id))OriginalWorkspaceLaunch)(object,selector,url,configuration,completion);
}

static NSButton *Button(NSView *root) {
    if ([root isKindOfClass:NSButton.class] && [root.identifier isEqual:@"haogouInputSourceGuard"]) return (NSButton *)root;
    for (NSView *child in root.subviews) {NSButton *button=Button(child);if(button)return button;}
    return nil;
}

static void FinishAfterChild(NSUInteger attempt) {
    NSString *childPath=[Root stringByAppendingPathComponent:@"input-source-guard-ui.json"];
    NSDictionary *child=nil;
    NSData *bytes=[NSData dataWithContentsOfFile:childPath];
    if(bytes) child=[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
    if(!child && attempt<100) {dispatch_after(dispatch_time(DISPATCH_TIME_NOW,200*NSEC_PER_MSEC),dispatch_get_main_queue(),^{FinishAfterChild(attempt+1);});return;}
    BOOL passed=ParentSandbox && CorrectHelper && Launches==1 && Acknowledged && [child[@"passed"] boolValue] && [child[@"launch_argument_count"] integerValue]==1 && ![child[@"startup_request_environment_present"] boolValue];
    NSDictionary *report=@{@"passed":@(passed),@"sandboxed_settings_process":@(ParentSandbox),@"correct_embedded_helper":@(CorrectHelper),@"actual_workspace_launches":@(Launches),@"window_open_acknowledged":@(Acknowledged),@"arguments_and_environment_ignored_by_system":@([child[@"launch_argument_count"] integerValue]==1 && ![child[@"startup_request_environment_present"] boolValue]),@"formal_profile_used":@NO,@"keyboard_events_posted":@NO};
    [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[Root stringByAppendingPathComponent:@"guard-launch-chain.json"] atomically:YES];
    if(OpenObserver)[NSDistributedNotificationCenter.defaultCenter removeObserver:OpenObserver];
}

__attribute__((constructor)) static void VerifyLaunchChain(void) {
    Root=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSDictionary *helper=[NSDictionary dictionaryWithContentsOfFile:[Root stringByAppendingPathComponent:@"HaoGouInput.app/Contents/Helpers/HaoGouInputGuard.app/Contents/Info.plist"]];
    Source=helper[@"HaoGouGuardTargetSource"];
    if(![Source hasPrefix:@"dev.ht"])_exit(81);
    Method method=class_getInstanceMethod(NSWorkspace.class,@selector(openApplicationAtURL:configuration:completionHandler:));
    OriginalWorkspaceLaunch=method_setImplementation(method,(IMP)ObserveLaunch);
    OpenObserver=[NSDistributedNotificationCenter.defaultCenter addObserverForName:[Source stringByAppendingString:@".guardSettingsOpened"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
        if([note.userInfo[@"request"] isEqual:Request] && [note.userInfo[@"source"] isEqual:Source])Acknowledged=[note.userInfo[@"opened"] boolValue];
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        id isolation=((id(*)(id,SEL))objc_msgSend)(NSClassFromString(@"HaoGouTestIsolation"),NSSelectorFromString(@"status"));
        ParentSandbox=[isolation[@"sandbox_ready"] boolValue];
        id controller=((id(*)(id,SEL))objc_msgSend)(NSClassFromString(@"SGOfflinePreferencesRuntime"),NSSelectorFromString(@"currentController"));
        NSWindow *panel=((id(*)(id,SEL))objc_msgSend)(controller,NSSelectorFromString(@"m_panel"));
        NSButton *button=Button(panel.contentView);
        if(button)[button sendAction:button.action to:button.target];
        FinishAfterChild(0);
    });
}
