#import "input_source_guard_client.h"
#import <AppKit/AppKit.h>
#import <objc/message.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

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

BOOL HaoGouGuardConfigurationEnabled(NSString *profile,NSString *source) {
    NSString *directory=[[profile stringByResolvingSymlinksInPath] stringByAppendingPathComponent:@"InputSourceGuard"];
    if (![directory isEqual:directory.stringByResolvingSymlinksInPath]) return NO;
    NSString *path=[directory stringByAppendingPathComponent:@"configuration.json"];
    int descriptor=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    if (descriptor<0) return NO;
    struct stat info;
    if (fstat(descriptor,&info)!=0 || !S_ISREG(info.st_mode) || info.st_uid!=getuid() || info.st_nlink!=1 || info.st_size<0 || info.st_size>32768) {close(descriptor);return NO;}
    NSMutableData *data=[NSMutableData dataWithLength:32769];
    ssize_t count=read(descriptor,data.mutableBytes,data.length);
    close(descriptor);
    if (count<0 || count>32768) return NO;
    data.length=count;
    NSDictionary *value=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![value isKindOfClass:NSDictionary.class]) return NO;
    id enabled=value[@"enabled"],schema=value[@"schema"];
    if (![enabled isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)enabled)!=CFBooleanGetTypeID() || ![enabled boolValue] ||
        ![schema isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)schema)==CFBooleanGetTypeID() || [schema compare:@2]!=NSOrderedSame ||
        ![value[@"source"] isEqual:source] || ![value[@"excluded"] isKindOfClass:NSArray.class]) return NO;
    if (![[NSSet setWithArray:@[@"schema",@"enabled",@"excluded",@"source"]] isEqualToSet:[NSSet setWithArray:value.allKeys]]) return NO;
    NSArray *applications=value[@"excluded"];
    if (applications.count>64 || [NSSet setWithArray:applications].count!=applications.count) return NO;
    for (id application in applications) if (![application isKindOfClass:NSString.class] || [application length]>255 ||
        [application rangeOfString:@"^[A-Za-z0-9][A-Za-z0-9-]*(\\.[A-Za-z0-9-]+)+$" options:NSRegularExpressionSearch].location==NSNotFound) return NO;
    return YES;
}

static void LaunchGuard(BOOL settings,void (^completion)(NSError *)) {
    NSUInteger generation=settings?++GuardSettingsGeneration:GuardSettingsGeneration;
    NSBundle *host=GuardHost();
    NSString *helper=[host.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/HaoGouInputGuard.app"];
    NSWorkspaceOpenConfiguration *configuration=NSWorkspaceOpenConfiguration.configuration;
    configuration.activates=settings;
#ifdef HAOGOU_TEST_SANDBOX
    configuration.arguments=settings?@[@"--settings-test",@HAOGOU_TEST_ROOT]:@[@"--run-test",@HAOGOU_TEST_ROOT];
    configuration.activates=NO;
#else
    configuration.arguments=@[settings?@"--settings":@"--run"];
#endif
    NSString *appearance=[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua,NSAppearanceNameAqua]];
    NSString *theme=[appearance isEqual:NSAppearanceNameDarkAqua]?@"dark":@"light";
    BOOL pinned=NSApp.keyWindow && NSApp.keyWindow.level>=NSFloatingWindowLevel;
    NSString *request=NSUUID.UUID.UUIDString;
    configuration.environment=@{@"HAOGOU_GUARD_APPEARANCE":theme,@"HAOGOU_GUARD_PINNED":pinned?@"1":@"0",@"HAOGOU_GUARD_SETTINGS_REQUEST":settings?request:@""};
    HaoGouGuardSettingsRequest *pending=nil;
    if (settings) {
        [ActiveGuardSettingsRequest finish:nil];
        pending=[HaoGouGuardSettingsRequest new];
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
    }
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:helper] configuration:configuration completionHandler:^(NSRunningApplication *app,NSError *error){
        dispatch_async(dispatch_get_main_queue(),^{
            if (settings) { if (error) [pending finish:error];else [pending sendAttempt:0]; }
            else if (completion) completion(error);
        });
    }];
}

void HaoGouOpenGuardSettings(void (^completion)(NSError *error)) { LaunchGuard(YES,completion); }

// 辅助程序只在输入法启动时拉起；中途退出后，好狗被切走时补拉起，一分钟内最多检查一次。
void HaoGouEnsureInputGuard(void) {
    static NSTimeInterval checked;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (checked>0 && now-checked<60) return;
    checked=now;
    NSString *helper=[GuardHost().bundlePath stringByAppendingPathComponent:@"Contents/Helpers/HaoGouInputGuard.app"];
    NSString *identifier=[NSBundle bundleWithPath:helper].bundleIdentifier;
    if (!identifier || [NSRunningApplication runningApplicationsWithBundleIdentifier:identifier].count>0) return;
    HaoGouResumeInputGuard();
}

void HaoGouResumeInputGuard(void) {
#ifndef HAOGOU_TEST_SANDBOX
    if (![GuardHost().infoDictionary[@"HaoGouGuardValidated"] boolValue]) return;
    id config=((id(*)(id,SEL))objc_msgSend)(NSClassFromString(@"SGInputConfig"),NSSelectorFromString(@"sharedInstance"));
    NSString *path=((id(*)(id,SEL))objc_msgSend)(config,NSSelectorFromString(@"preferencefilePath"));
    if (![path isKindOfClass:NSString.class]) return;
    NSString *profile=path.stringByDeletingLastPathComponent;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        if (HaoGouGuardConfigurationEnabled(profile,HAOGOU_INPUT_SOURCE)) dispatch_async(dispatch_get_main_queue(),^{LaunchGuard(NO,nil);});
    });
#endif
}
