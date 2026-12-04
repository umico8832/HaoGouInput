#import "input_source_guard_input.h"
#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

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

static NSURL *GuardHelperURL(void) {
    return [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Helpers/HaoGouInputGuard.app"];
}

static void ResumeInputGuard(void) {
#ifndef HAOGOU_TEST_SANDBOX
    if (![NSBundle.mainBundle.infoDictionary[@"HaoGouGuardValidated"] boolValue]) return;
    id config=((id(*)(id,SEL))objc_msgSend)(NSClassFromString(@"SGInputConfig"),NSSelectorFromString(@"sharedInstance"));
    NSString *path=((id(*)(id,SEL))objc_msgSend)(config,NSSelectorFromString(@"preferencefilePath"));
    if (![path isKindOfClass:NSString.class]) return;
    NSString *profile=path.stringByDeletingLastPathComponent;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        if (!HaoGouGuardConfigurationEnabled(profile,HAOGOU_INPUT_SOURCE)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSWorkspaceOpenConfiguration *configuration = NSWorkspaceOpenConfiguration.configuration;
            configuration.activates = NO;
            configuration.arguments = @[@"--run"];
            [NSWorkspace.sharedWorkspace openApplicationAtURL:GuardHelperURL() configuration:configuration completionHandler:nil];
        });
    });
#endif
}

// 辅助程序只在输入法启动时拉起；中途退出后，好狗被切走时补拉起，一分钟内最多检查一次。
static void EnsureInputGuard(void) {
    static NSTimeInterval checked;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (checked>0 && now-checked<60) return;
    checked=now;
    NSString *identifier=[NSBundle bundleWithURL:GuardHelperURL()].bundleIdentifier;
    if (!identifier || [NSRunningApplication runningApplicationsWithBundleIdentifier:identifier].count>0) return;
    ResumeInputGuard();
}

static IMP previousDeactivate;
static void GuardDeactivate(id controller, SEL selector, id sender) {
    ((void (*)(id, SEL, id))previousDeactivate)(controller, selector, sender);
    EnsureInputGuard();
}

void HaoGouInstallInputGuard(Class controller) {
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { ResumeInputGuard(); }];
    Method deactivate = class_getInstanceMethod(controller, @selector(deactivateServer:));
    previousDeactivate = method_setImplementation(deactivate, (IMP)GuardDeactivate);
}
