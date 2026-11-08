#import "input_source_guard_client.mm"
#import <objc/runtime.h>

static NSString *ResponseMode;
static NSMutableArray *Requests;
static void FakeLaunch(id object,SEL selector,NSURL *url,NSWorkspaceOpenConfiguration *configuration,void (^completion)(NSRunningApplication *,NSError *)) {
    NSCAssert([url.path hasPrefix:@HAOGOU_TEST_ROOT],@"Synthetic helper path required");
    if ([ResponseMode isEqual:@"hung_launch"]) return;
    completion(nil,[ResponseMode isEqual:@"launch_error"]?[NSError errorWithDomain:@"GuardRequestFixture" code:1 userInfo:nil]:nil);
}
static void Pump(NSTimeInterval seconds) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
static void Check(NSMutableDictionary *checks,NSString *name,BOOL value) {NSCAssert(value,@"%@",name);checks[name]=@(value);}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        Method launch=class_getInstanceMethod(NSWorkspace.class,@selector(openApplicationAtURL:configuration:completionHandler:));
        method_setImplementation(launch,(IMP)FakeLaunch);
        Requests=[NSMutableArray array];
        id responder=[NSDistributedNotificationCenter.defaultCenter addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".showGuardSettings"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            [Requests addObject:note.userInfo[@"request"]];
            NSString *source=[ResponseMode isEqual:@"wrong_source"]?[HAOGOU_INPUT_SOURCE stringByAppendingString:@".other"]:HAOGOU_INPUT_SOURCE;
            NSString *request=[ResponseMode isEqual:@"old_request"]?@"00000000-0000-0000-0000-000000000001":note.userInfo[@"request"];
            NSDictionary *value=@{@"source":source,@"request":request,@"opened":@(![ResponseMode isEqual:@"window_rejected"])};
            [NSDistributedNotificationCenter.defaultCenter postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".guardSettingsOpened"] object:nil userInfo:value deliverImmediately:YES];
            if([ResponseMode isEqual:@"duplicate"]) [NSDistributedNotificationCenter.defaultCenter postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".guardSettingsOpened"] object:nil userInfo:value deliverImmediately:YES];
        }];
        NSMutableDictionary *checks=[NSMutableDictionary dictionary];
        for(NSString *mode in @[@"success",@"duplicate",@"launch_error",@"window_rejected",@"wrong_source",@"old_request"]) {
            ResponseMode=mode;__block NSUInteger calls=0;__block NSError *failure=nil;
            HaoGouOpenGuardSettings(^(NSError *error){calls++;failure=error;});Pump(.2);
            if([mode isEqual:@"wrong_source"] || [mode isEqual:@"old_request"]) {
                Check(checks,[mode stringByAppendingString:@"_ignored"],calls==0 && ActiveGuardSettingsRequest!=nil);
                [ActiveGuardSettingsRequest sendAttempt:17];
            }
            BOOL expectedError=[@[@"launch_error",@"window_rejected",@"wrong_source",@"old_request"] containsObject:mode];
            Check(checks,[mode stringByAppendingString:@"_completes_once"],calls==1 && (failure!=nil)==expectedError && ActiveGuardSettingsRequest==nil);
        }
        ResponseMode=@"success";[Requests removeAllObjects];
        __block NSUInteger first=0,second=0;
        HaoGouOpenGuardSettings(^(NSError *error){first++;});
        HaoGouOpenGuardSettings(^(NSError *error){second++;});
        NSString *current=ActiveGuardSettingsRequest.identifier;
        Pump(.2);
        Check(checks,@"superseded_request_completes_once",first==1 && second==1);
        Check(checks,@"superseded_request_never_posts",Requests.count==1 && [Requests.firstObject isEqual:current]);
        ResponseMode=@"hung_launch";__block NSUInteger expired=0;__block NSError *timeout=nil;
        HaoGouOpenGuardSettings(^(NSError *error){expired++;timeout=error;});
        Pump(6.3);
        Check(checks,@"missing_workspace_callback_times_out",expired==1 && [timeout.domain isEqual:@"HaoGouInputGuardLaunch"] && timeout.code==2 && ActiveGuardSettingsRequest==nil);
        [NSDistributedNotificationCenter.defaultCenter removeObserver:responder];
        Check(checks,@"no_window_shown",NSApp.windows.count==0);
        NSDictionary *report=@{@"passed":@YES,@"checks":checks,@"scope":@"Synthetic request and acknowledgement lifecycle; NSWorkspace intercepted, no helper launch or source selection"};
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding].UTF8String);
    }
}
