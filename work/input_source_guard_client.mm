#import "input_source_guard_client.h"
#import <AppKit/AppKit.h>

static NSUInteger GuardSettingsGeneration;
@interface HaoGouGuardSettingsRequest : NSObject
@property(copy) NSString *identifier;
@property(copy) NSString *theme;
@property BOOL pinned;
@property NSUInteger generation;
@property BOOL finished;
@property(strong) id observer;
@property(copy) void (^completion)(NSError *);
- (void)finish:(NSError *)error;
- (void)sendAttempt:(NSUInteger)attempt;
@end
static HaoGouGuardSettingsRequest *ActiveGuardSettingsRequest;

static NSError *GuardLaunchError(NSInteger code) {
    return [NSError errorWithDomain:@"HaoGouInputGuardLaunch" code:code userInfo:@{NSLocalizedDescriptionKey:@"未能打开输入源保持设置，请重试。"}];
}

@implementation HaoGouGuardSettingsRequest
- (void)finish:(NSError *)error {
    if (self.finished) return;
    self.finished=YES;
    if (self.observer) [NSDistributedNotificationCenter.defaultCenter removeObserver:self.observer];
    self.observer=nil;
    void (^completion)(NSError *)=self.completion;self.completion=nil;
    if (ActiveGuardSettingsRequest==self) ActiveGuardSettingsRequest=nil;
    if (completion) completion(error);
}
- (void)sendAttempt:(NSUInteger)attempt {
    if (self.finished || self.generation!=GuardSettingsGeneration) return;
    if (attempt==17) { [self finish:GuardLaunchError(2)];return; }
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".showGuardSettings"] object:nil
        userInfo:@{@"request":self.identifier,@"appearance":self.theme,@"source":HAOGOU_INPUT_SOURCE,@"pinned":@(self.pinned)} deliverImmediately:YES];
    __weak HaoGouGuardSettingsRequest *weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[weakSelf sendAttempt:attempt+1];});
}
@end

static NSBundle *GuardHost(void) {
    NSString *path=NSBundle.mainBundle.bundlePath;
    if ([NSBundle.mainBundle.bundleIdentifier isEqual:HAOGOU_SETTINGS_IDENTIFIER]) path=path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    return [NSBundle bundleWithPath:path];
}

void HaoGouOpenGuardSettings(void (^completion)(NSError *)) {
    NSUInteger generation=++GuardSettingsGeneration;
    NSBundle *host=GuardHost();
    NSString *helper=[host.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/HaoGouInputGuard.app"];
    NSWorkspaceOpenConfiguration *configuration=NSWorkspaceOpenConfiguration.configuration;
    configuration.activates=YES;
#ifdef HAOGOU_TEST_SANDBOX
    configuration.arguments=@[@"--settings-test",@HAOGOU_TEST_ROOT];
    configuration.activates=NO;
#else
    configuration.arguments=@[@"--settings"];
#endif
    NSString *appearance=[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua,NSAppearanceNameAqua]];
    NSString *theme=[appearance isEqual:NSAppearanceNameDarkAqua]?@"dark":@"light";
    BOOL pinned=NSApp.keyWindow && NSApp.keyWindow.level>=NSFloatingWindowLevel;
    NSString *request=NSUUID.UUID.UUIDString;
    configuration.environment=@{@"HAOGOU_GUARD_APPEARANCE":theme,@"HAOGOU_GUARD_PINNED":pinned?@"1":@"0",@"HAOGOU_GUARD_SETTINGS_REQUEST":request};
    [ActiveGuardSettingsRequest finish:nil];
    HaoGouGuardSettingsRequest *pending=[HaoGouGuardSettingsRequest new];
    pending.identifier=request;pending.theme=theme;pending.pinned=pinned;pending.generation=generation;pending.completion=completion;
    ActiveGuardSettingsRequest=pending;
    __weak HaoGouGuardSettingsRequest *weakPending=pending;
    pending.observer=[NSDistributedNotificationCenter.defaultCenter addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".guardSettingsOpened"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
        HaoGouGuardSettingsRequest *current=weakPending;
        if (!current || ![note.userInfo[@"request"] isEqual:current.identifier] || ![note.userInfo[@"source"] isEqual:HAOGOU_INPUT_SOURCE]) return;
        id opened=note.userInfo[@"opened"];
        if (![opened isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)opened)!=CFBooleanGetTypeID()) return;
        [current finish:[opened boolValue]?nil:GuardLaunchError(3)];
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC),dispatch_get_main_queue(),^{[weakPending finish:GuardLaunchError(2)];});
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:helper] configuration:configuration completionHandler:^(NSRunningApplication *app,NSError *error){
        dispatch_async(dispatch_get_main_queue(),^{
            if (error) [pending finish:error];else [pending sendAttempt:0];
        });
    }];
}
