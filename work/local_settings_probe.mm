#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "local_settings.h"
#import "settings_ui_bridge.h"
#include <dlfcn.h>

static id Object(id object,const char *name) { return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(name)); }
static IMP OriginalSkinLoad;
static NSMutableArray *LoadedModes;
static NSMutableArray *LoadResults;
static BOOL ObserveSkinLoad(id object,SEL selector,id path,BOOL dark,NSError **error) {
    if (!LoadedModes) LoadedModes=[NSMutableArray array];
    [LoadedModes addObject:@(dark)];
    NSError *__autoreleasing local=nil;
    BOOL result=((BOOL(*)(id,SEL,id,BOOL,NSError **))OriginalSkinLoad)(object,selector,path,dark,error ?: &local);
    if (!LoadResults) LoadResults=[NSMutableArray array];
    [LoadResults addObject:@{@"loaded":@(result),@"error_code":@(local.code),@"error_domain":local.domain ?: @"",@"description":local.localizedDescription ?: @""}];
    return result;
}
static void Require(BOOL ok,NSString *stage) { if (!ok) @throw [NSException exceptionWithName:@"SettingsVerificationFailed" reason:stage userInfo:nil]; }
static id<HaoGouSettingsBackend> Backend(void) {
    auto shared=(id<HaoGouSettingsBackend>(*)(void))dlsym(RTLD_DEFAULT,"HaoGouSettingsBackendShared");
    Require(shared!=nullptr,@"settings backend entry exists");
    return shared();
}
static NSPopUpButton *ThemeChoice(NSView *root) {
    if ([root.identifier isEqual:@"haogouCandidateTheme"]) return (NSPopUpButton *)root;
    for (NSView *child in root.subviews) {NSPopUpButton *choice=ThemeChoice(child);if (choice) return choice;}
    return nil;
}
static void Preview(NSWindow *panel,NSString *name) {
    NSView *frame=panel.contentView.superview;
    [frame layoutSubtreeIfNeeded];
    NSBitmapImageRep *bitmap=[frame bitmapImageRepForCachingDisplayInRect:frame.bounds];
    [frame cacheDisplayInRect:frame.bounds toBitmapImageRep:bitmap];
    NSString *directory=[[NSString stringWithUTF8String:getenv("HAOGOU_SETTINGS_REPORT")] stringByDeletingLastPathComponent];
    [[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[directory stringByAppendingPathComponent:name] atomically:YES];
}
static NSNumber *Brightness(void) {
    id source=Object(Object((id)objc_getClass("SGSkinLoader"),"defaultLoader"),"candiView");
    id frames=Object(source,"rowSLBgAnimationFrames");
    id first=[Object(frames,"frames") firstObject];
    NSImage *image=Object(first,"image");
    NSBitmapImageRep *bitmap=image.TIFFRepresentation?[[NSBitmapImageRep alloc] initWithData:image.TIFFRepresentation]:nil;
    if (!bitmap || bitmap.pixelsWide<1 || bitmap.pixelsHigh<1) return nil;
    NSColor *rgb=[[bitmap colorAtX:bitmap.pixelsWide/2 y:bitmap.pixelsHigh/2] colorUsingColorSpace:NSColorSpace.genericRGBColorSpace];
    return rgb?@((rgb.redComponent+rgb.greenComponent+rgb.blueComponent)/3):nil;
}
__attribute__((constructor)) static void TestLocalSettings(void) {
    Class loader=objc_getClass("SGSkinLoader");
    Method load=class_getInstanceMethod(loader,sel_registerName("loadSkinAtPath:mode:error:"));
    if (load) OriginalSkinLoad=method_setImplementation(load,(IMP)ObserveSkinLoad);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try {
            NSError *error=nil;
            NSDictionary *before=HaoGouReadLocalSettings(&error);
            Require(before!=nil && !error,@"read");
            NSString *phase=[NSString stringWithUTF8String:getenv("HAOGOU_SETTINGS_PHASE")];
            if ([phase isEqual:@"watch"]) {
                Require(HaoGouApplyLocalSettings(@{@"theme":@"1"},&error),@"watch initial light");
                NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_SETTINGS_REPORT")];
                [@"ready" writeToFile:[path stringByAppendingString:@".ready"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                __block NSUInteger attempts=0;
                [NSTimer scheduledTimerWithTimeInterval:.1 repeats:YES block:^(NSTimer *timer){
                    BOOL received=[HaoGouReadLocalSettings(nil)[@"theme"] isEqual:@"2"] && Brightness().doubleValue<.5;
                    if (received || ++attempts>150) {
                        [timer invalidate];
                        NSDictionary *result=@{@"passed":@(received),@"preferences_notification_applied":@(received)};
                        [[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] writeToFile:path atomically:YES];
                    }
                }];
                return;
            } else if ([phase isEqual:@"restart"]) {
                Require([before[@"theme"] isEqual:@"2"],@"restart theme");
                report[@"theme_survived_restart"]=@YES;
            } else {
                Require(!HaoGouApplyLocalSettings(@{@"theme":@"0"},&error),@"reject follow-system write");
                Require(!HaoGouApplyLocalSettings(@{@"language":@"1",@"keyEnableCloudRequest":@"1"},&error),@"reject unknown key");
                Require([HaoGouReadLocalSettings(nil) isEqual:before],@"invalid request preserves settings");
                if ([phase isEqual:@"preferences"]) {
                    BOOL newInterface=![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqual:@"0"];
                    if (newInterface) {
                        NSWindow *panel=nil;
                        for (NSWindow *window in NSApp.windows) if ([window.identifier isEqual:@"HaoGouSettingsUI"]) panel=window;
                        Require(panel!=nil,@"new settings window exists without fallback");
                        id<HaoGouSettingsBackend> backend=Backend();
                        for (NSNumber *index in @[@0,@1]) {
                            Require([backend setThemeIndex:index.integerValue],@"new theme action saves");
                            Require(backend.themeIndex==index.integerValue,@"new theme action reads back");
                            Require([HaoGouReadLocalSettings(nil)[@"theme"] isEqual:index.boolValue?@"2":@"1"],@"new theme uses local save chain");
                            NSString *appearance=index.boolValue?NSAppearanceNameDarkAqua:NSAppearanceNameAqua;
                            Require([[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:appearance],@"new settings appearance follows theme");
                        }
                        report[@"interface"]=@"new";
                        report[@"theme_action_path"]=@"settings backend";
                    } else {
                        id controller=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
                        NSWindow *panel=Object(controller,"m_panel");
                        NSToolbar *toolbar=Object(controller,"m_toolbar");
                        toolbar.selectedItemIdentifier=[toolbar.items[1] itemIdentifier];
                        ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),1);
                        NSPopUpButton *choices=ThemeChoice(panel.contentView);
                        Require(choices && [choices.itemTitles isEqual:@[@"深色",@"浅色"]],@"two local theme choices");
                        [choices selectItemAtIndex:1]; [choices sendAction:choices.action to:choices.target];
                        Require([HaoGouReadLocalSettings(nil)[@"theme"] isEqual:@"1"],@"light UI action");
                        Require([[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameAqua],@"light settings appearance");
                        Preview(panel,@"settings-light.png");
                        [choices selectItemAtIndex:0]; [choices sendAction:choices.action to:choices.target];
                        Require([HaoGouReadLocalSettings(nil)[@"theme"] isEqual:@"2"],@"dark UI action");
                        Require([[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua],@"dark settings appearance");
                        Preview(panel,@"settings-dark.png");
                        id common=Object(controller,"commonViewViewController");
                        NSMutableDictionary *tags=[NSMutableDictionary dictionary];
                        for (NSString *name in @[@"m_cnEnPop",@"m_jianFanPop",@"m_quanBanJiao"]) {
                            NSPopUpButton *control=Object(common,name.UTF8String);
                            NSMutableArray *items=[NSMutableArray array];
                            for (NSMenuItem *item in control.itemArray) [items addObject:@{@"title":item.title,@"tag":@(item.tag)}];
                            tags[name]=items;
                        }
                        report[@"native_default_choices"]=tags;
                        NSView *frame=panel.contentView.superview;
                        NSBitmapImageRep *bitmap=[frame bitmapImageRepForCachingDisplayInRect:frame.bounds];
                        [frame cacheDisplayInRect:frame.bounds toBitmapImageRep:bitmap];
                        NSString *image=[[[NSString stringWithUTF8String:getenv("HAOGOU_SETTINGS_REPORT")] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"settings-with-theme.png"];
                        [[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:image atomically:YES];
                        report[@"interface"]=@"legacy";
                        report[@"theme_action_path"]=@"native popup target/action";
                    }
                    report[@"two_theme_ui_actions_passed"]=@YES;
                } else {
                    Require(HaoGouApplyLocalSettings(@{@"theme":@"1"},&error),@"apply light");
                    NSNumber *light=Brightness();
                    Require(HaoGouApplyLocalSettings(@{@"theme":@"2"},&error),@"apply dark");
                    NSNumber *dark=Brightness();
                    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
                    NSString *skin=Object(config,"detailSkinPath");
                    report[@"skin_path_exists"]=@([NSFileManager.defaultManager fileExistsAtPath:skin]);
                    report[@"skin_path_leaf"]=skin.lastPathComponent ?: @"";
                    report[@"native_appearance_mode"]=@(((int(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("intObjectForKey:"),@"keyAppearanceMode"));
                    report[@"loaded_dark_modes"]=LoadedModes ?: @[];
                    report[@"load_results"]=LoadResults ?: @[];
                    report[@"light_background_brightness"]=light ?: @(-1);
                    report[@"dark_background_brightness"]=dark ?: @(-1);
                    Require(light && dark && light.doubleValue-dark.doubleValue>.3,@"actual candidate background changes");
                    for (NSString *key in @[@"language",@"script",@"width"]) {
                        for (NSString *value in @[@"0",@"1"]) {
                            Require(HaoGouApplyLocalSettings(@{key:value},&error),@"apply bounded default");
                            Require([HaoGouReadLocalSettings(nil)[key] isEqual:value],@"read bounded default");
                        }
                        Require(HaoGouApplyLocalSettings(@{key:before[key]},&error),@"restore default");
                    }
                    report[@"six_default_updates_passed"]=@YES;
                }
                report[@"validation_preserves_settings"]=@YES;
                id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
                NSString *preferences=Object(config,"preferencefilePath");
                NSString *backup=[preferences stringByAppendingString:@".failure-test-backup"];
                NSDictionary *prior=HaoGouReadLocalSettings(nil);
                NSFileManager *files=NSFileManager.defaultManager;
                Require([files moveItemAtPath:preferences toPath:backup error:&error],@"prepare save failure");
                @try {
                    Require([files createDirectoryAtPath:preferences withIntermediateDirectories:NO attributes:nil error:&error],@"block settings destination");
                    Require(!HaoGouApplyLocalSettings(@{@"theme":@"1"},&error),@"report save failure");
                    Require([HaoGouReadLocalSettings(nil) isEqual:prior],@"save failure preserves cache");
                    if ([phase isEqual:@"preferences"] && ![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqual:@"0"]) {
                        id<HaoGouSettingsBackend> backend=Backend();
                        Require(![backend setThemeIndex:0] && backend.themeIndex==1 && backend.statusMessage.length>0,@"new theme save failure preserves value and reports error");
                        report[@"bridge_save_failure_preserves_settings"]=@YES;
                    }
                    report[@"save_failure_preserves_settings"]=@YES;
                } @finally {
                    [files removeItemAtPath:preferences error:nil];
                    Require([files moveItemAtPath:backup toPath:preferences error:&error],@"restore settings destination");
                }
            }
            BOOL hidden=YES;
            for (NSWindow *window in NSApp.windows) hidden &= !window.isVisible;
            Require(hidden && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"background focus protection");
            report[@"background_windows_hidden"]=@YES;
            report[@"passed"]=@YES;
        } @catch(NSException *exception) {
            report[@"passed"]=@NO; report[@"failed_stage"]=exception.reason ?: exception.name;
        }
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil]
            writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_SETTINGS_REPORT")] atomically:YES];
    });
}
