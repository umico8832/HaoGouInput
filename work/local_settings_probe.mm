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
static BOOL HasThemeChoice(NSView *root) {
    if ([root.identifier isEqual:@"haogouCandidateTheme"]) return YES;
    for (NSView *child in root.subviews) if (HasThemeChoice(child)) return YES;
    return NO;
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
static IMP EffectiveGetter;
static NSUInteger AppearanceReads;
static id ObserveAppearanceRead(id object,SEL selector,id key) {
    if ([key isEqual:@"keyAppearanceMode"]) AppearanceReads++;
    return ((id(*)(id,SEL,id))EffectiveGetter)(object,selector,key);
}
static void CheckAppearance(id config,NSMutableDictionary *report) {
    Require([((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),@"keyAppearanceMode") isEqual:@"2"],@"native object getter forces dark");
    Method getter=class_getInstanceMethod([config class],sel_registerName("objectForKey:"));
    EffectiveGetter=method_setImplementation(getter,(IMP)ObserveAppearanceRead);
    NSUInteger prior=AppearanceReads;
    int mode=0;BOOL dark=NO;NSUInteger integerReads=0;
    @try {
        mode=((int(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("intObjectForKey:"),@"keyAppearanceMode");
        integerReads=AppearanceReads-prior;
        dark=((BOOL(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("boolObjectForKey:"),@"keyAppearanceMode");
    }
    @finally { method_setImplementation(getter,EffectiveGetter); }
    Require(mode==2 && integerReads>0,@"native integer getter delegates through intercepted object getter");
    Require(dark && AppearanceReads-prior>integerReads,@"native boolean getter delegates through intercepted object getter");
    report[@"native_appearance_mode"]=@(mode);
    report[@"integer_getter_object_reads"]=@(integerReads);
    report[@"boolean_getter_object_reads"]=@(AppearanceReads-prior-integerReads);
    NSString *preferences=Object(config,"preferencefilePath");
    Require([[NSDictionary dictionaryWithContentsOfFile:preferences][@"keyAppearanceMode"] isEqual:@"1"],@"stored light preference remains unchanged");
    report[@"stored_appearance_mode"]=@"1";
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
            Require(before!=nil && !error && !before[@"theme"],@"read local settings without theme");
            id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
            CheckAppearance(config,report);
            NSString *phase=[NSString stringWithUTF8String:getenv("HAOGOU_SETTINGS_PHASE")];
            if ([phase isEqual:@"watch"]) {
                Require(HaoGouApplyLocalSettings(@{@"language":@"0"},&error),@"watch initial language");
                NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_SETTINGS_REPORT")];
                [@"ready" writeToFile:[path stringByAppendingString:@".ready"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                __block NSUInteger attempts=0;
                [NSTimer scheduledTimerWithTimeInterval:.1 repeats:YES block:^(NSTimer *timer){
                    BOOL received=[HaoGouReadLocalSettings(nil)[@"language"] isEqual:@"1"];
                    if (received || ++attempts>150) {
                        [timer invalidate];
                        NSDictionary *result=@{@"passed":@(received),@"preferences_notification_applied":@(received),@"setting":@"language"};
                        [[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] writeToFile:path atomically:YES];
                    }
                }];
                return;
            } else if ([phase isEqual:@"restart"]) {
                report[@"dark_with_stored_light_after_restart"]=@YES;
            } else {
                NSData *stored=[NSData dataWithContentsOfFile:Object(config,"preferencefilePath")];
                for (NSString *value in @[@"0",@"1",@"2"]) {
                    error=nil;
                    Require(!HaoGouApplyLocalSettings(@{@"theme":value},&error) && error.code==3,@"reject every theme write");
                    Require(!HaoGouApplyLocalSettings(@{@"language":@"1",@"theme":value},&error),@"reject mixed theme write atomically");
                }
                Require(!HaoGouApplyLocalSettings(@{@"keyAppearanceMode":@"2"},&error),@"reject native theme key");
                Require(!HaoGouApplyLocalSettings(@{@"language":@"1",@"keyEnableCloudRequest":@"1"},&error),@"reject unknown key");
                Require([HaoGouReadLocalSettings(nil) isEqual:before],@"invalid request preserves settings");
                Require([[NSData dataWithContentsOfFile:Object(config,"preferencefilePath")] isEqual:stored],@"rejected writes leave file unchanged");
                report[@"theme_writes_rejected"]=@YES;
                if ([phase isEqual:@"preferences"]) {
                    BOOL newInterface=![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqual:@"0"];
                    NSWindow *panel=nil;
                    if (newInterface) {
                        for (NSWindow *window in NSApp.windows) if ([window.identifier isEqual:@"HaoGouSettingsUI"]) panel=window;
                        Require(panel!=nil,@"new settings window exists without fallback");
                        id<HaoGouSettingsBackend> backend=Backend();
                        Require(![backend respondsToSelector:sel_registerName("themeIndex")] && ![backend respondsToSelector:sel_registerName("setThemeIndex:")],@"obsolete bridge selectors are absent");
                        report[@"interface"]=@"new";
                    } else {
                        id controller=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
                        panel=Object(controller,"m_panel");
                        NSToolbar *toolbar=Object(controller,"m_toolbar");
                        toolbar.selectedItemIdentifier=[toolbar.items[1] itemIdentifier];
                        ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),1);
                        Require(!HasThemeChoice(panel.contentView),@"legacy theme row is absent");
                        report[@"interface"]=@"legacy";
                    }
                    Require([[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua],@"settings window is dark with stored light preference");
                    report[@"settings_window_dark"]=@YES;
                } else {
                    NSNumber *dark=Brightness();
                    NSString *skin=Object(config,"detailSkinPath");
                    report[@"skin_path_exists"]=@([NSFileManager.defaultManager fileExistsAtPath:skin]);
                    report[@"skin_path_leaf"]=skin.lastPathComponent ?: @"";
                    report[@"loaded_dark_modes"]=LoadedModes ?: @[];
                    report[@"load_results"]=LoadResults ?: @[];
                    report[@"dark_background_brightness"]=dark ?: @(-1);
                    Require(LoadedModes.count>0 && ![LoadedModes containsObject:@NO],@"candidate loader only requests dark skin");
                    for (NSDictionary *result in LoadResults) Require([result[@"loaded"] boolValue],@"dark skin loads successfully");
                    Require(dark && dark.doubleValue<.5,@"actual candidate background is dark with stored light preference");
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
                NSString *preferences=Object(config,"preferencefilePath");
                NSString *backup=[preferences stringByAppendingString:@".failure-test-backup"];
                NSDictionary *prior=HaoGouReadLocalSettings(nil);
                NSFileManager *files=NSFileManager.defaultManager;
                Require([files moveItemAtPath:preferences toPath:backup error:&error],@"prepare save failure");
                @try {
                    Require([files createDirectoryAtPath:preferences withIntermediateDirectories:NO attributes:nil error:&error],@"block settings destination");
                    NSString *changed=[prior[@"language"] isEqual:@"0"]?@"1":@"0";
                    error=nil;
                    Require(!HaoGouApplyLocalSettings(@{@"language":changed},&error) && error.code==4,@"report save failure");
                    Require([HaoGouReadLocalSettings(nil) isEqual:prior],@"save failure preserves cache");
                    report[@"save_failure_preserves_settings"]=@YES;
                } @finally {
                    Require([files trashItemAtURL:[NSURL fileURLWithPath:preferences] resultingItemURL:nil error:&error],@"trash blocked settings destination");
                    Require([files moveItemAtPath:backup toPath:preferences error:&error],@"restore settings destination");
                }
                if ([phase isEqual:@"preferences"]) {
                    Require(HaoGouApplyLocalSettings(@{@"language":@"1"},&error),@"save local language from settings process");
                    Require([HaoGouReadLocalSettings(nil)[@"language"] isEqual:@"1"],@"settings language action saves");
                }
                CheckAppearance(config,report);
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
