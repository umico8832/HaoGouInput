#import "test_isolation.h"
#import "developer_window.h"
#import <objc/runtime.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>

static NSDictionary *Session;
static BOOL SandboxReady;
static IMP OriginalShowWindow;

static NSString *Literal(NSString *value) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:@[value] options:NSJSONWritingWithoutEscapingSlashes error:nil];
    NSString *array=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return [array substringWithRange:NSMakeRange(1,array.length-2)];
}

static void ShowDeveloperWindow(id object,SEL selector,id sender) {
    if (!HaoGouPlaceDeveloperWindow(object)) return;
    ((void(*)(id,SEL,id))OriginalShowWindow)(object,selector,sender);
}

NSString *HaoGouTestSandboxProfile(NSString *base) {
    NSString *path=[@HAOGOU_TEST_ROOT stringByAppendingPathComponent:@"session.json"];
    NSData *descriptor=[NSData dataWithContentsOfFile:path];
    if (!descriptor) _exit(79);
    Session=[NSJSONSerialization JSONObjectWithData:descriptor options:0 error:nil];
    NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
    NSString *mainIdentifier=[HAOGOU_INPUT_SOURCE substringToIndex:[HAOGOU_INPUT_SOURCE length]-[@".pinyin" length]];
    NSString *bundle=NSBundle.mainBundle.bundlePath.stringByResolvingSymlinksInPath;
    NSArray *protectedPaths=Session[@"protected_paths"],*probes=Session[@"probe_paths"];
    if (![Session[@"namespace"] isEqual:@HAOGOU_TEST_NAMESPACE] ||
        (![identifier isEqual:mainIdentifier] && ![identifier isEqual:HAOGOU_SETTINGS_IDENTIFIER]) ||
        ![Session[@"bundle_identifiers"] containsObject:identifier] ||
        ![bundle hasPrefix:[@HAOGOU_TEST_ROOT stringByAppendingString:@"/"]] ||
        ![Session[@"ready"] boolValue] ||
        ![protectedPaths isKindOfClass:NSArray.class] || protectedPaths.count<8 ||
        ![probes isKindOfClass:NSArray.class] || probes.count==0 ||
        ![protectedPaths containsObject:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/HaoGouInput"]] ||
        ![protectedPaths containsObject:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/SGOff"]]) _exit(79);
    NSMutableString *profile=[base mutableCopy];
    [profile appendString:@"(deny file-read* file-write*"];
    for (NSString *root in Session[@"protected_paths"]) [profile appendFormat:@" (subpath %@)",Literal(root)];
    [profile appendString:@")(deny process-exec"];
    for (NSString *root in Session[@"production_apps"]) [profile appendFormat:@" (subpath %@)",Literal(root)];
    [profile appendString:@")"];
    if ([Session[@"foreground"] boolValue] && [identifier hasSuffix:@".preferences"]) {
        Method method=class_getInstanceMethod(NSWindow.class,@selector(makeKeyAndOrderFront:));
        OriginalShowWindow=method_setImplementation(method,(IMP)ShowDeveloperWindow);
    }
    return profile;
}

void HaoGouTestSandboxReady(void) { SandboxReady=YES; }

@implementation HaoGouTestIsolation
+ (NSDictionary *)status {
    BOOL reads=YES,writes=YES;
    for (NSString *path in Session[@"probe_paths"]) {
        int descriptor=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW);
        if (descriptor>=0) {close(descriptor);reads=NO;}
        else reads&=(errno==EACCES || errno==EPERM);
        descriptor=open(path.fileSystemRepresentation,O_WRONLY|O_NOFOLLOW);
        if (descriptor>=0) {close(descriptor);writes=NO;}
        else writes&=(errno==EACCES || errno==EPERM);
    }
    return @{@"sandbox_ready":@(SandboxReady),@"production_reads_denied":@(reads),@"production_writes_denied":@(writes),@"probe_paths_checked":@([Session[@"probe_paths"] count])};
}
@end
