#import <AppKit/AppKit.h>
#include <dlfcn.h>

static void SeedSettingsPage(void) {
    NSString *page=NSProcessInfo.processInfo.environment[@"HAOGOU_SEED_PAGE"];
    if (page) [NSUserDefaults.standardUserDefaults setObject:page forKey:@"HaoGouSettingsUIPage"];
    NSString *oldFrame=NSProcessInfo.processInfo.environment[@"HAOGOU_SEED_OLD_FRAME"];
    if (oldFrame) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"HaoGouSettingsUIPosition"];
        [NSUserDefaults.standardUserDefaults setObject:oldFrame forKey:@"NSWindow Frame HaoGouSettingsUI"];
    }
}

static BOOL RunSemanticSettingsProbe(const char *suite) {
    if (!getenv("HAOGOU_SEMANTIC_PROBE")) return NO;
    NSString *path=[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"HaoGouSettingsUI.dylib"];
    void *library=dlopen(path.fileSystemRepresentation,RTLD_NOW|RTLD_LOCAL);
    void (*run)(const char *)=library?(void(*)(const char *))dlsym(library,"HaoGouRunSettingsProbe"):nullptr;
    if (run) run(suite);
    else {
        NSString *report=NSProcessInfo.processInfo.environment[@"HAOGOU_SEMANTIC_REPORT"];
        NSDictionary *failure=@{@"passed":@NO,@"level":@"L1",@"failure":@"semantic probe entry is missing"};
        [[NSJSONSerialization dataWithJSONObject:failure options:0 error:nil] writeToFile:report atomically:YES];
    }
    return YES;
}

// 用应用外观模拟系统切到浅色或深色，返回窗口实际跟到的外观。旧界面的面板要等事件循环转过才换外观，最多等一秒。
static inline NSAppearanceName SettingsWindowFollow(NSWindow *window,NSAppearanceName name) {
    NSApp.appearance=[NSAppearance appearanceNamed:name];
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:1];
    for (;;) {
        NSAppearanceName actual=[window.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]];
        if ([actual isEqual:name] || limit.timeIntervalSinceNow<0) return actual;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    }
}

// 设置窗口不自己定外观：系统切到浅色和深色，窗口都要跟着变。通过时返回 nil。
static inline NSString *SettingsAppearanceFailure(NSWindow *window) {
    if (window.appearance || NSApp.appearance) return @"settings window does not force an appearance";
    NSString *failure=nil;
    for (NSAppearanceName name in @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]) {
        NSAppearanceName actual=SettingsWindowFollow(window,name);
        if (![actual isEqual:name]) { failure=[NSString stringWithFormat:@"settings window follows %@, actual %@",name,actual]; break; }
    }
    NSApp.appearance=nil;
    return failure;
}

static void RequireLegacySettingsWindow(void) {
    for (NSWindow *window in NSApp.windows)
        if ([window.identifier isEqual:@"HaoGouSettingsUI"])
            @throw [NSException exceptionWithName:@"UnexpectedSettingsInterface" reason:@"legacy path created a new settings window" userInfo:nil];
}
