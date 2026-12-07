#import "test_isolation.h"
#import "developer_window.h"
#import <objc/runtime.h>
#import <Carbon/Carbon.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <dlfcn.h>
#include <atomic>
#include <cstring>

static NSDictionary *Session;
static BOOL SandboxReady;
static IMP OriginalShowWindow;
static dispatch_source_t OwnerWatcher;
static char NativeTempHome[4096];
static void *NativeHomeCaller;
static std::atomic<unsigned> NativeTempRedirects{0};

// Redirect only the pinned engine temporary-path resolver; the process's HOME
// and all unrelated environment queries keep their original values.
__attribute__((noinline)) static char *IsolatedNativeGetenv(const char *name) {
    if (NativeHomeCaller && __builtin_return_address(0)==NativeHomeCaller && name && strcmp(name,"HOME")==0) {
        NativeTempRedirects++;
        return NativeTempHome;
    }
    return getenv(name);
}
__attribute__((used)) static struct {const void *replacement; const void *original;} NativeHomeInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)IsolatedNativeGetenv,(const void *)getenv};
static void IsolationFailure(const char *stage) {
    dprintf(STDERR_FILENO,"HaoGou test isolation rejected stage: %s\n",stage);
    _exit(79);
}
static void RestoreTestInputSource(void) {
    if (![Session[@"foreground"] boolValue]) return;
    TISInputSourceRef active=TISCopyCurrentKeyboardInputSource();
    CFStringRef raw=active?(CFStringRef)TISGetInputSourceProperty(active,kTISPropertyInputSourceID):nil;
    BOOL own=raw && [(__bridge NSString *)raw isEqual:Session[@"source_id"]];
    if (active) CFRelease(active);
    NSString *previous=Session[@"restore_source_id"];
    if (!own || !previous.length || [previous isEqual:Session[@"source_id"]]) return;
    NSDictionary *filter=@{(__bridge NSString *)kTISPropertyInputSourceID:previous};
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)filter,true);
    if (sources && CFArrayGetCount(sources)) TISSelectInputSource((TISInputSourceRef)CFArrayGetValueAtIndex(sources,0));
    if (sources) CFRelease(sources);
}
static void NoApplicationActivation(id object,SEL selector,BOOL flag) {}
static void NoWindowOrdering(id object,SEL selector,id sender) {}
static void NoRelativeOrdering(id object,SEL selector,NSWindowOrderingMode mode,NSInteger relative) {}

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
    NSString *registered=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Input Methods/HaoGouTest%s.app",HAOGOU_TEST_NAMESPACE]];
    BOOL registeredTest=[Session[@"foreground"] boolValue] &&
        ([bundle isEqual:registered] || [bundle isEqual:[registered stringByAppendingPathComponent:@"Contents/HaoGouSettings.app"]]);
    NSArray *protectedPaths=Session[@"protected_paths"],*probes=Session[@"probe_paths"];
    if (![Session[@"source_id"] isEqual:HAOGOU_INPUT_SOURCE]) IsolationFailure("source_identity");
    NSString *tempHome=[@HAOGOU_TEST_ROOT stringByAppendingPathComponent:@"native-home"];
    BOOL tempDirectory=NO;
    if (![Session[@"native_temp_home"] isEqual:tempHome] ||
        ![tempHome.stringByResolvingSymlinksInPath isEqual:tempHome] ||
        ![NSFileManager.defaultManager fileExistsAtPath:tempHome isDirectory:&tempDirectory] || !tempDirectory ||
        strlcpy(NativeTempHome,tempHome.fileSystemRepresentation,sizeof(NativeTempHome))>=sizeof(NativeTempHome))
        IsolationFailure("native_temp_home");
    void *resolver=dlsym(RTLD_MAIN_ONLY,"_ZN10t_fileUtil18GetCurrentUserPathEPc");
    uint32_t instruction=0;
    if (resolver) memcpy(&instruction,(char *)resolver+0x3c,sizeof(instruction));
    if (!resolver || (instruction&0xfc000000)!=0x94000000) IsolationFailure("native_temp_resolver");
    NativeHomeCaller=(char *)resolver+0x40;
    if (![Session[@"connection"] isEqual:[@HAOGOU_TEST_NAMESPACE stringByAppendingString:@"_IME_Connection"]]) IsolationFailure("connection_identity");
    if (![Session[@"namespace"] isEqual:@HAOGOU_TEST_NAMESPACE] ||
        (![identifier isEqual:mainIdentifier] && ![identifier isEqual:HAOGOU_SETTINGS_IDENTIFIER]) ||
        ![Session[@"bundle_identifiers"] containsObject:identifier] ||
        (![bundle hasPrefix:[@HAOGOU_TEST_ROOT stringByAppendingString:@"/"]] && !registeredTest) ||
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
    // 前台激活时系统要读当前输入法的程序包，读不到会退回 ABC；只放开读取，资源与内嵌设置程序仍不可读，代码不可加载。
    for (NSString *root in Session[@"production_apps"])
        [profile appendFormat:@"(allow file-read* (subpath %@))(deny file-read-data (subpath %@) (subpath %@))(deny file-map-executable (subpath %@))",Literal(root),
            Literal([root stringByAppendingPathComponent:@"Contents/Resources"]),Literal([root stringByAppendingPathComponent:@"Contents/SGOffPreference.app"]),Literal(root)];
    [profile appendFormat:@"(deny file-read* file-write* (subpath %@))",Literal([NSHomeDirectory() stringByAppendingPathComponent:@".sogouinput"])];
    if ([Session[@"foreground"] boolValue] && [identifier hasSuffix:@".preferences"]) {
        Method method=class_getInstanceMethod(NSWindow.class,@selector(makeKeyAndOrderFront:));
        OriginalShowWindow=method_setImplementation(method,(IMP)ShowDeveloperWindow);
    }
    BOOL quiet=getenv("HAOGOU_TEST_QUIET_STARTUP") && strcmp(getenv("HAOGOU_TEST_QUIET_STARTUP"),"1")==0;
    if (![Session[@"foreground"] boolValue] || quiet) {
        Method activate=class_getInstanceMethod(NSApplication.class,@selector(activateIgnoringOtherApps:));
        method_setImplementation(activate,(IMP)NoApplicationActivation);
        for (NSString *name in @[@"makeKeyAndOrderFront:",@"orderFront:",@"orderFrontRegardless"]) {
            Method method=class_getInstanceMethod(NSWindow.class,NSSelectorFromString(name));
            method_setImplementation(method,(IMP)NoWindowOrdering);
        }
        method_setImplementation(class_getInstanceMethod(NSWindow.class,@selector(orderWindow:relativeTo:)),(IMP)NoRelativeOrdering);
    }
    return profile;
}

// 在产品重映射的下层隔离旧 DO 名。产品回归时，HT 也只能误连本会话的替身。
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static IMP OriginalDORegister, OriginalDOLookup, OriginalDOConnection;
static NSString *TestDOName(NSString *name) {
    return [name isEqual:@"SOGOU_NOTIFY_SERVER"] ? [HAOGOU_INPUT_SOURCE stringByAppendingString:@".legacyNotifyFixture"] : name;
}
static BOOL TestDORegister(id obj,SEL sel,NSString *name) {
    return ((BOOL(*)(id,SEL,id))OriginalDORegister)(obj,sel,TestDOName(name));
}
static id TestDOLookup(id obj,SEL sel,NSString *name,NSString *host) {
    return ((id(*)(id,SEL,id,id))OriginalDOLookup)(obj,sel,TestDOName(name),host);
}
static id TestDOConnection(id obj,SEL sel,NSString *name,NSString *host) {
    return ((id(*)(id,SEL,id,id))OriginalDOConnection)(obj,sel,TestDOName(name),host);
}
static void IsolateLegacyDO(void) {
    Class cls=NSConnection.class;
    OriginalDORegister=method_setImplementation(class_getInstanceMethod(cls,@selector(registerName:)),(IMP)TestDORegister);
    OriginalDOLookup=method_setImplementation(class_getClassMethod(cls,@selector(rootProxyForConnectionWithRegisteredName:host:)),(IMP)TestDOLookup);
    OriginalDOConnection=method_setImplementation(class_getClassMethod(cls,@selector(connectionWithRegisteredName:host:)),(IMP)TestDOConnection);
}
#pragma clang diagnostic pop

void HaoGouTestSandboxReady(void) {
    IsolateLegacyDO();
    SandboxReady=YES;
    pid_t owner=[Session[@"owner_pid"] intValue];
    if (owner<=1) _exit(80);
    OwnerWatcher=dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC,owner,DISPATCH_PROC_EXIT,dispatch_get_global_queue(QOS_CLASS_UTILITY,0));
    if (!OwnerWatcher) _exit(80);
    dispatch_source_set_event_handler(OwnerWatcher,^{RestoreTestInputSource();_exit(80);});
    dispatch_resume(OwnerWatcher);
}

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
    NSString *sharedTemp=[NSHomeDirectory() stringByAppendingPathComponent:@".sogouinput"];
    int temporary=open(sharedTemp.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW);
    BOOL sharedDenied=temporary<0 && (errno==EACCES || errno==EPERM);
    if (temporary>=0) close(temporary);
    return @{@"sandbox_ready":@(SandboxReady),@"production_reads_denied":@(reads),@"production_writes_denied":@(writes),@"probe_paths_checked":@([Session[@"probe_paths"] count]),
        @"native_temp_redirect_ready":@(NativeHomeCaller!=nullptr),@"native_temp_redirects":@(NativeTempRedirects.load()),@"shared_native_temp_read_denied":@(sharedDenied)};
}
@end
