#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <unistd.h>

static NSMutableArray *Launches;
static NSMutableArray *Notifications;
static void CaptureLaunch(id object,SEL selector,NSURL *url,NSWorkspaceOpenConfiguration *configuration,void (^completion)(NSRunningApplication *,NSError *)) {
    [Launches addObject:@{@"path":url.path,@"arguments":configuration.arguments ?: @[],@"environment":configuration.environment ?: @{}}];
    if (completion) completion(NSRunningApplication.currentApplication,nil);
}
static void Require(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:@"StatisticsRequestFailure" reason:reason userInfo:nil];
}
__attribute__((constructor)) static void VerifyStatisticsRequest(void) {
    Launches=[NSMutableArray array];Notifications=[NSMutableArray array];
    method_setImplementation(class_getInstanceMethod(NSWorkspace.class,@selector(openApplicationAtURL:configuration:completionHandler:)),(IMP)CaptureLaunch);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[@{@"level":@"L1",@"personal_data_used":@NO} mutableCopy];
        @try {
            NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
            Require([identifier hasSuffix:@".inputmethod"],@"background HT input identity exists");
            NSString *prefix=[identifier substringToIndex:identifier.length-@".inputmethod".length];
            NSString *settings=[prefix stringByAppendingString:@".preferences"];
            NSDistributedNotificationCenter *center=NSDistributedNotificationCenter.defaultCenter;
            [center addObserverForName:[prefix stringByAppendingString:@".openLocalPreferences"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
                if (![note.userInfo[@"target"] isEqual:settings]) return;
                [Notifications addObject:@{@"name":note.name,@"userInfo":note.userInfo}];
                [center postNotificationName:[prefix stringByAppendingString:@".preferencesOpened"] object:settings userInfo:@{@"request":note.userInfo[@"request"]} deliverImmediately:YES];
            }];
            NSViewController *controller=[[objc_getClass("SGInputStatPopViewController") alloc] initWithNibName:@"SGInputStatPopViewController" bundle:NSBundle.mainBundle];
            (void)controller.view;
            NSView *row=nil;
            for (NSView *child in controller.view.subviews) if ([NSStringFromClass(child.class) isEqual:@"HaoGouPopoverActionRow"]) row=child;
            Require(row && ((id(*)(id,SEL))objc_msgSend)(row,sel_registerName("target"))==controller &&
                    ((SEL(*)(id,SEL))objc_msgSend)(row,sel_registerName("action"))==sel_registerName("openInputStatPanel:"),@"statistics popover exposes its real settings action");
            Require([row accessibilityPerformPress],@"popover action delivered");
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
                @try {
                    Require(Launches.count==1 && Notifications.count>=1,@"popover requests launch and scoped navigation");
                    Require(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"popover request stays in the background");
                    for (NSWindow *window in NSApp.windows) Require(!window.isVisible,@"popover test stays hidden");
                    report[@"launch"]=Launches.firstObject;report[@"notification"]=Notifications.firstObject;
                    report[@"passed"]=@YES;
                } @catch (NSException *error) { report[@"passed"]=@NO;report[@"failure"]=error.reason; }
                [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:NSProcessInfo.processInfo.environment[@"HAOGOU_STATISTICS_REQUEST_REPORT"] atomically:YES];
            });
        } @catch (NSException *error) {
            report[@"passed"]=@NO;report[@"failure"]=error.reason;
            [[NSJSONSerialization dataWithJSONObject:report options:0 error:nil] writeToFile:NSProcessInfo.processInfo.environment[@"HAOGOU_STATISTICS_REQUEST_REPORT"] atomically:YES];
        }
    });
}
