#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Carbon/Carbon.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <initializer_list>
#include <unistd.h>
#include <sys/stat.h>
#include <fcntl.h>
#import "preferences_runtime.h"
#include <dlfcn.h>
#import "ui_helpers.h"
#import "statistics_storage.h"
#import "statistics_heatmap.h"
#import "input_source_guard_client.h"
#import "settings_ui_bridge.h"

static IMP OriginalInitPage, OriginalSwitchTab, OriginalRefreshTab, OriginalPrefGetter, OriginalRegisterProviders;
static IMP OriginalAnimationRect,OriginalKeyboardReload,OriginalLoadPreferencesNib,OriginalBeginSheet;
static NSArray *NativePreferenceObjects;
static BOOL LoadingNativePreferences;
static IMP OriginalAnimatedFrame,OriginalZoom,OriginalWindowLevel;
static const CGFloat SettingsContentWidth=540;
static const CGFloat StatisticsHeadingHeight=50;
static const char StatisticsViewKey=1, StatisticsTimerKey=2;
static const char SaveStatusObserverKey=5;
static const char InterfaceSettingsKey=6;
static const char ViewportKey=7, WindowPositionObserverKey=9, CurrentPageKey=10, OriginalFramesKey=11;
static __weak id ActiveSettingsController;
static NSInteger RequestedTab=1;
static BOOL HasExplicitOpenRequest;
static BOOL NewSettingsFailed;
static NSWindow *BackupWindow;
static IMP OriginalPhraseLoad,OriginalPhraseSave,OriginalSynUserPath,OriginalSettingsEngineInit,OriginalPhraseWrite,OriginalChangePreferenceSet;
static thread_local NSUInteger PhrasePathScope;
static BOOL RestoredPhraseFile;
static thread_local BOOL ReadingRestoredPhrases;
static NSString *ProfileRoot(void);
static IMP OriginalMemoryPhrases;
static thread_local BOOL RestoredPhrasesReadFailed;
static NSInteger ReadMemoryPhrases(id object,SEL selector,NSMutableArray *rows) {
    if (!ReadingRestoredPhrases) return ((NSInteger(*)(id,SEL,id))OriginalMemoryPhrases)(object,selector,rows);
    NSString *binary=[ProfileRoot() stringByAppendingPathComponent:@"sgim_phrases.bin"];
    struct stat info;
    if (lstat(binary.fileSystemRepresentation,&info)) {
        RestoredPhrasesReadFailed=errno!=ENOENT;
        return 0;
    }
    if (!S_ISREG(info.st_mode) || info.st_uid!=getuid() || info.st_nlink!=1) {
        RestoredPhrasesReadFailed=YES;
        return 0;
    }
    // 原生文件读取接口接受导出文本。匿名文件没有可遗留的短语副本；/dev/fd 的每次打开共用偏移。
    FILE *scratch=tmpfile();
    NSInteger read=-1;
    if (scratch) {
        int fd=fileno(scratch);
        NSString *path=[NSString stringWithFormat:@"/dev/fd/%d",fd];
        using NativeReader=int(*)(int,NSString *,NSMutableArray *);
        static NativeReader reader=(NativeReader)dlsym(RTLD_MAIN_ONLY,"core_read_abbr_bridge");
        @try {
            BOOL exported=fcntl(fd,F_SETFD,FD_CLOEXEC)==0 && ((BOOL(*)(id,SEL,id,id))objc_msgSend)(NSClassFromString(@"SGAbbrPersistence"),
                sel_registerName("exportAbbrFromSource:toDestination:"),binary,path);
            if (reader && exported && lseek(fd,0,SEEK_SET)==0) {
                // 与 +[SGAbbrSync readAbbrFromFile:toArray:] 相同的两次原生调用，每次从文件头开始。
                int count=reader(0,path,nil);
                if (count>=0 && lseek(fd,0,SEEK_SET)==0) {
                    read=count ? reader(count,path,rows) : 0;
                    if (read!=count) read=-1;
                }
            }
        } @finally { fclose(scratch); }
    }
    RestoredPhrasesReadFailed=read<0;
    return MAX(read,0);
}
static thread_local NSUInteger PhraseSaveScope;
static thread_local BOOL PhraseWriteSucceeded;
static const char PhraseSaveResultKey=20;
static const char PhraseLoadedKey=21;
static BOOL SettingsEngineReady,SettingsResourceAvailable,PhraseSaveAttempted;
static NSArray *SettingsEngineParameters;
static NSUInteger SettingsEngineInitCalls,PhraseSaveStage;
static NSInteger PhraseSystemError;
struct PhraseInitDiagnostics {int first,second,third;long long elapsed;};
static PhraseInitDiagnostics SettingsEngineDiagnostics;
static BOOL OpenRequestedTab(NSInteger index);
static void ArrangePage(id controller,NSInteger index,BOOL resetScroll);

@interface SGOfflinePreferencesRuntime : NSObject
+ (id)currentController;
@end
@implementation SGOfflinePreferencesRuntime
+ (id)currentController { return ActiveSettingsController; }
@end

static id Object(id receiver, const char *selector) {
    SEL sel=sel_registerName(selector);
    return [receiver respondsToSelector:sel]?((id(*)(id,SEL))objc_msgSend)(receiver,sel):nil;
}
// 新设置界面是默认；HAOGOU_NEW_SETTINGS=0 退回旧界面，动态库加载失败时也自动退回。
static BOOL NewSettingsEnabled(void) {
    return !NewSettingsFailed && ![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqualToString:@"0"];
}
static void OrderSettingsWindow(id object,SEL selector,NSWindowOrderingMode mode,NSInteger relative) {
    if (NewSettingsEnabled() && (LoadingNativePreferences || object==Object(ActiveSettingsController,"m_panel")) && mode!=NSWindowOut) return;
    struct objc_super parent={object,class_getSuperclass(objc_getClass("SGDragPanel"))};
    ((void(*)(struct objc_super *,SEL,NSWindowOrderingMode,NSInteger))objc_msgSendSuper)(&parent,selector,mode,relative);
}
static BOOL ShowNewSettings(BOOL statistics) {
    static void *library;
    typedef void *(*ShowFunction)(bool);
    static ShowFunction show;
    if (!library) {
        NSString *path=[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"HaoGouSettingsUI.dylib"];
        library=dlopen(path.fileSystemRepresentation,RTLD_NOW|RTLD_LOCAL);
        if (library) show=(ShowFunction)dlsym(library,"HaoGouSettingsUIShow");
    }
    NSWindow *window=show?(__bridge NSWindow *)show(statistics):nil;
    if (!window) {
        NewSettingsFailed=YES;
        NSLog(@"HaoGouSettingsUI could not open, using native settings");
        return NO;
    }
    [Object(ActiveSettingsController,"m_panel") orderOut:nil];
    HaoGouSettingsBackendNotifyChanged();
    [NSApp activateIgnoringOtherApps:YES];
    return YES;
}
static void Void(id receiver, const char *selector, id value) {
    SEL sel=sel_registerName(selector);
    if ([receiver respondsToSelector:sel]) ((void(*)(id,SEL,id))objc_msgSend)(receiver,sel,value);
}
static NSString *ProfileRoot(void) {
    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
    NSString *path=Object(config,"preferencefilePath");
    return [path stringByDeletingLastPathComponent];
}
static id LocalPhrasePath(id object,SEL selector) {
    return PhrasePathScope?ProfileRoot():((id(*)(id,SEL))OriginalSynUserPath)(object,selector);
}
static BOOL SettingsEngineInit(id object,SEL selector,id version,id compile,id platform,id system,id user,void *diagnostics) {
    if (SettingsEngineReady) {
        if (diagnostics) *(PhraseInitDiagnostics *)diagnostics=SettingsEngineDiagnostics;
        return YES;
    }
    if (version && compile && platform) SettingsEngineParameters=@[version,compile,platform];
    SettingsEngineInitCalls++;
    SettingsEngineDiagnostics={};
    if (diagnostics) *(PhraseInitDiagnostics *)diagnostics=SettingsEngineDiagnostics;
    NSString *host=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSString *resources=[host stringByAppendingPathComponent:@"Contents/Resources/SogouImeKernelResources.bundle/SogouInput"];
    SettingsResourceAvailable=[host.pathExtension isEqual:@"app"] && [NSFileManager.defaultManager fileExistsAtPath:resources];
    if (!SettingsResourceAvailable || !ProfileRoot().length) return NO;
    SettingsEngineReady=((BOOL(*)(id,SEL,id,id,id,id,id,void *))OriginalSettingsEngineInit)(object,selector,version,compile,platform,resources,ProfileRoot(),diagnostics ?: &SettingsEngineDiagnostics);
    if (diagnostics) SettingsEngineDiagnostics=*(PhraseInitDiagnostics *)diagnostics;
    return SettingsEngineReady;
}
static BOOL EnsureSettingsEngine(void) {
    if (!NSThread.isMainThread) return NO;
    if (SettingsEngineReady) return YES;
    if (!SettingsEngineParameters) {
        // Sandboxed system launches can omit the arguments used by native initialization.
        NSString *host=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        NSDictionary *info=[NSBundle bundleWithPath:host].infoDictionary;
        NSString *version=info[@"CFBundleFullVersion"],*compile=info[@"SGBuildDate"];
        NSString *platform=NSProcessInfo.processInfo.operatingSystemVersionString;
        if (!version.length || !compile.length || !platform.length) return NO;
        SettingsEngineParameters=@[version,compile,platform];
    }
    return ((BOOL(*)(id,SEL,id,id,id,id,id,void *))objc_msgSend)((id)objc_getClass("SGEngineLifecycle"),
        sel_registerName("initWithImeVersion:compileTime:osVersion:sysPath:usrPath:initDiagnostics:"),
        SettingsEngineParameters[0],SettingsEngineParameters[1],SettingsEngineParameters[2],nil,nil,nullptr);
}
static BOOL PhraseFailure(NSUInteger stage,NSError *error) {PhraseSaveStage=stage;PhraseSystemError=error.code;return NO;}
static id PhraseField(id object,const char *name) {
    Ivar field=class_getInstanceVariable([object class],name);
    return field?object_getIvar(object,field):nil;
}
static void PreparePhraseDraft(id object) {
    for (const char *name : {"m_abbrSetArrayAll","m_abbrSetArray","m_abbrDictSort"}) {
        Ivar field=class_getInstanceVariable([object class],name);
        if (field && !object_getIvar(object,field)) object_setIvarWithStrongDefault(object,field,
            strcmp(name,"m_abbrDictSort")==0?(id)[NSMutableDictionary dictionary]:(id)[NSMutableArray array]);
    }
}
static void ShowPhraseFailure(id object,NSUInteger stage,BOOL loading) {
    NSWindow *window=PhraseField(object,"m_win");
    dispatch_async(dispatch_get_main_queue(),^{if (window.isVisible && !window.attachedSheet) {
        NSAlert *alert=[NSAlert new];
        alert.messageText=loading?@"自定义短语暂未加载（P08）":[NSString stringWithFormat:@"自定义短语未保存（P%02lu）",(unsigned long)stage];
        alert.informativeText=loading?@"已有短语暂时无法读取，列表可能不完整。请保留窗口，稍后重试；当前修改尚未保存。":
            @"刚才的修改还在当前列表中。请保留窗口，重试保存或手动备份这些修改。";
        [alert addButtonWithTitle:@"好"];
        [alert beginSheetModalForWindow:window completionHandler:nil];
    }});
}
static void PublishPhraseStatus(NSString *request) {
    NSDictionary *status=@{@"request":request ?: @"",@"version":NSBundle.mainBundle.infoDictionary[@"HaoGouProjectVersion"] ?: @"",@"engine_ready":@(SettingsEngineReady),@"engine_init_calls":@(SettingsEngineInitCalls),@"resources_available":@(SettingsResourceAvailable),@"engine_codes":@[@(SettingsEngineDiagnostics.first),@(SettingsEngineDiagnostics.second),@(SettingsEngineDiagnostics.third)],@"save_attempted":@(PhraseSaveAttempted),@"save_stage":@(PhraseSaveStage),@"system_error":@(PhraseSystemError)};
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".customPhraseStatus"] object:HAOGOU_SETTINGS_IDENTIFIER userInfo:status deliverImmediately:YES];
}
static BOOL WriteLocalPhrases(id object,SEL selector,NSMutableArray *rows,NSString *path) {
    if (!PhraseSaveScope) return ((BOOL(*)(id,SEL,id,id))OriginalPhraseWrite)(object,selector,rows,path);
    NSMutableArray *pending=[NSMutableArray arrayWithCapacity:rows.count];
    NSMapTable *originals=[NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory];
    for (NSDictionary *row in rows) {
        NSMutableDictionary *copy=[row mutableCopy];
        [pending addObject:copy];
        [originals setObject:row forKey:copy];
    }
    NSFileManager *files=NSFileManager.defaultManager;
    NSDictionary *attributes=[files attributesOfItemAtPath:path error:nil];
    if (attributes && ![attributes[NSFileType] isEqual:NSFileTypeRegular]) return PhraseFailure(2,nil);
    NSString *stage=[[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:[@".haogou-phrases-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *error=nil;
    @try {
        if (attributes && ![files copyItemAtPath:path toPath:stage error:&error]) return PhraseFailure(3,error);
        if (!((BOOL(*)(id,SEL,id,id))OriginalPhraseWrite)(object,selector,pending,stage)) return PhraseFailure(4,nil);
        if (![[files attributesOfItemAtPath:stage error:nil][NSFileType] isEqual:NSFileTypeRegular]) return PhraseFailure(5,nil);
        NSData *data=[NSData dataWithContentsOfFile:stage options:NSDataReadingMappedIfSafe error:&error];
        if (!data) return PhraseFailure(6,error);
        PhraseWriteSucceeded=[data writeToFile:path options:NSDataWritingAtomic error:&error];
        if (!PhraseWriteSucceeded) PhraseFailure(7,error);
        if (PhraseWriteSucceeded) {
            // 写入结果放回原来的行对象：列表显示的数组和完整数组共用这些对象，换成副本后编辑结果不再显示。
            NSMutableArray *written=[NSMutableArray arrayWithCapacity:pending.count];
            for (NSMutableDictionary *row in pending) {
                id original=[originals objectForKey:row];
                if ([original isKindOfClass:NSMutableDictionary.class]) {[original setDictionary:row];[written addObject:original];}
                else [written addObject:row];
            }
            [rows setArray:written];
            ((void(*)(id,SEL))objc_msgSend)((id)objc_getClass("SGInputCore"),sel_registerName("changeAbbr"));
        }
    } @finally {
        [files removeItemAtPath:stage error:nil];
    }
    return PhraseWriteSucceeded;
}
static BOOL PhraseSaveSucceeded(id object,SEL selector) {return [objc_getAssociatedObject(object,&PhraseSaveResultKey) boolValue];}
static BOOL PhraseLoadSucceeded(id object,SEL selector) {return [objc_getAssociatedObject(object,&PhraseLoadedKey) boolValue];}
static void ReadNativePhraseRows(id object,SEL selector,BOOL reload) {
    BOOL previous=ReadingRestoredPhrases;
    ReadingRestoredPhrases=RestoredPhraseFile;
    RestoredPhrasesReadFailed=NO;
    @try { ((void(*)(id,SEL,BOOL))OriginalPhraseLoad)(object,selector,reload); }
    @finally { ReadingRestoredPhrases=previous; }
}
static void LoadLocalPhrases(id object,SEL selector,BOOL reload) {
    if (!EnsureSettingsEngine()) {PreparePhraseDraft(object);ShowPhraseFailure(object,8,YES);return;}
    BOOL loaded=[objc_getAssociatedObject(object,&PhraseLoadedKey) boolValue];
    NSArray *pending=(loaded || RestoredPhraseFile)?@[]:[PhraseField(object,"m_abbrSetArrayAll") copy];
    for (NSDictionary *row in pending) if (![row[@"type"] isEqual:@"add"]) {
        ShowPhraseFailure(object,8,YES);
        return;
    }
    PhrasePathScope++;
    @try {
        ReadNativePhraseRows(object,selector,reload);
        if (RestoredPhrasesReadFailed) {
            objc_setAssociatedObject(object,&PhraseLoadedKey,@NO,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ShowPhraseFailure(object,8,YES);
            return;
        }
        NSMutableArray *rows=PhraseField(object,"m_abbrSetArrayAll");
        if (![rows isKindOfClass:NSMutableArray.class]) {ShowPhraseFailure(object,8,YES);return;}
        for (NSDictionary *row in pending) {
            BOOL exists=((BOOL(*)(id,SEL,id,id))objc_msgSend)(object,sel_registerName("isAbbrExist:abbrPhrase:"),row[@"abbrPy"],row[@"abbrPhrase"]);
            if (exists) continue;
            NSMutableDictionary *restored=[row mutableCopy];
            [rows addObject:restored];
            ((void(*)(id,SEL,id))objc_msgSend)(object,sel_registerName("addShowAbbrSetArray:"),restored);
        }
        [PhraseField(object,"m_abbrSetTableView") reloadData];
        objc_setAssociatedObject(object,&PhraseLoadedKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    @finally {PhrasePathScope--;}
}
static void LoadLocalPhraseEditor(id object,SEL selector) {
    if (![objc_getAssociatedObject(object,&PhraseLoadedKey) boolValue]) LoadLocalPhrases(object,sel_registerName("loadData:"),NO);
}
static NSArray *PhraseContentsKey(NSDictionary *row) {
    return @[row[@"abbrPy"] ?: @"",row[@"abbrPhrase"] ?: @"",[row[@"pos"] description] ?: @"1",[row[@"isCheck"] description] ?: @"1"];
}
static void ReloadSavedPhraseOrder(id object) {
    NSArray *previous=[PhraseField(object,"m_abbrSetArrayAll") copy];
    NSMutableDictionary<NSArray *,NSMutableArray *> *originals=[NSMutableDictionary dictionary];
    for (NSDictionary *row in previous) {
        NSArray *key=PhraseContentsKey(row);
        if (!originals[key]) originals[key]=[NSMutableArray array];
        [originals[key] addObject:row];
    }
    // 原生写入会重排文件，而下一次编辑/删除按文件下标处理；重读顺序并保留界面行的对象身份。
    ReadNativePhraseRows(object,sel_registerName("loadData:"),YES);
    NSMutableArray *loaded=PhraseField(object,"m_abbrSetArrayAll"),*ordered=[NSMutableArray array];
    NSMapTable *replacements=[NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory];
    for (NSDictionary *row in loaded) {
        NSMutableArray *matches=originals[PhraseContentsKey(row)];
        NSMutableDictionary *original=matches.firstObject;
        if (original) {
            [matches removeObjectAtIndex:0];[original setDictionary:row];
            [replacements setObject:original forKey:row];[ordered addObject:original];
        } else [ordered addObject:row];
    }
    [loaded setArray:ordered];
    NSMutableArray *displayed=PhraseField(object,"m_abbrSetArray");
    for (NSUInteger index=0;index<displayed.count;index++) {
        id replacement=[replacements objectForKey:displayed[index]];
        if (replacement) displayed[index]=replacement;
    }
    [PhraseField(object,"m_abbrSetTableView") reloadData];
}
static void SaveLocalPhrases(id object,SEL selector) {
    PhraseSaveAttempted=YES;PhraseSaveStage=0;PhraseSystemError=0;
    PhrasePathScope++;PhraseSaveScope++;PhraseWriteSucceeded=NO;
    @try {
        if (!EnsureSettingsEngine()) PhraseFailure(1,nil);
        else {
            if (![objc_getAssociatedObject(object,&PhraseLoadedKey) boolValue]) LoadLocalPhrases(object,sel_registerName("loadData:"),NO);
            if (![objc_getAssociatedObject(object,&PhraseLoadedKey) boolValue]) PhraseFailure(8,nil);
            else {
                ((void(*)(id,SEL))OriginalPhraseSave)(object,selector);
                if (PhraseWriteSucceeded) ReloadSavedPhraseOrder(object);
            }
        }
    }
    @finally {PhrasePathScope--;PhraseSaveScope--;}
    objc_setAssociatedObject(object,&PhraseSaveResultKey,@(PhraseWriteSucceeded),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!PhraseWriteSucceeded) ShowPhraseFailure(object,PhraseSaveStage,NO);
}
static void InstallLocalPhrases(void) {
    Method memory=class_getClassMethod(objc_getClass("SGAbbrSync"),sel_registerName("readAbbrFromMemoryToArray:"));
    if (!memory || strcmp(method_getTypeEncoding(memory),"q24@0:8@16")) _exit(79);
    OriginalMemoryPhrases=method_setImplementation(memory,(IMP)ReadMemoryPhrases);
    Class manager=objc_getClass("SGAbbrManager");
    Method load=class_getInstanceMethod(manager,sel_registerName("loadData:"));
    Method localLoad=class_getInstanceMethod(manager,sel_registerName("loadAbbrLocalData"));
    Method exists=class_getInstanceMethod(manager,sel_registerName("isAbbrExist:abbrPhrase:"));
    Method add=class_getInstanceMethod(manager,sel_registerName("addShowAbbrSetArray:"));
    Method save=class_getInstanceMethod(manager,sel_registerName("saveAbbrSetToFile"));
    Method path=class_getClassMethod(objc_getClass("SGAccsStatistician"),sel_registerName("getSynUserPath"));
    Method engine=class_getClassMethod(objc_getClass("SGEngineLifecycle"),sel_registerName("initWithImeVersion:compileTime:osVersion:sysPath:usrPath:initDiagnostics:"));
    Method write=class_getClassMethod(objc_getClass("SGAbbrSync"),sel_registerName("writeAbbrFromArray:toPath:"));
    Method change=class_getClassMethod(objc_getClass("SGInputCore"),sel_registerName("changeAbbr"));
    if (!load || strcmp(method_getTypeEncoding(load),"v20@0:8B16") || !localLoad || strcmp(method_getTypeEncoding(localLoad),"v16@0:8") || !save || strcmp(method_getTypeEncoding(save),"v16@0:8") || !path || strcmp(method_getTypeEncoding(path),"@16@0:8")) _exit(79);
    if (!exists || strcmp(method_getTypeEncoding(exists),"B32@0:8@16@24") || !add || strcmp(method_getTypeEncoding(add),"v24@0:8@16")) _exit(79);
    OriginalPhraseLoad=method_setImplementation(load,(IMP)LoadLocalPhrases);
    method_setImplementation(localLoad,(IMP)LoadLocalPhraseEditor);
    OriginalPhraseSave=method_setImplementation(save,(IMP)SaveLocalPhrases);
    OriginalSynUserPath=method_setImplementation(path,(IMP)LocalPhrasePath);
    if (!engine || strcmp(method_getTypeEncoding(engine),"B64@0:8@16@24@32@40@48^{?=iiiq}56")) _exit(79);
    OriginalSettingsEngineInit=method_setImplementation(engine,(IMP)SettingsEngineInit);
    if (!write || strcmp(method_getTypeEncoding(write),"B32@0:8@16@24") || !change || strcmp(method_getTypeEncoding(change),"v16@0:8")) _exit(79);
    OriginalPhraseWrite=method_setImplementation(write,(IMP)WriteLocalPhrases);
    class_addMethod(manager,sel_registerName("haogouPhraseSaveSucceeded"),(IMP)PhraseSaveSucceeded,"B16@0:8");
    class_addMethod(manager,sel_registerName("haogouPhraseLoadSucceeded"),(IMP)PhraseLoadSucceeded,"B16@0:8");
}
static id PreferenceGetter(id self, SEL selector, NSString *key) {
    id value=((id(*)(id,SEL,id))OriginalPrefGetter)(self,selector,key);
    if ([key isEqualToString:@"keyPreferenceTab"] && (!value || [value integerValue]<0 || [value integerValue]>3)) return @"1";
    return value;
}
static void ChangeLocalPreferenceSet(id self,SEL selector,NSDictionary *changes) {
    if (BackupWindow) return;
    ((void(*)(id,SEL,id))OriginalChangePreferenceSet)(self,selector,changes);
    NSString *keyboard=changes[@"keyboardSelected"];
    if (keyboard.length) {
        NSPopUpButton *popup=Object(Object(ActiveSettingsController,"m_controllerKeyPress"),"m_keyboardButton");
        if (popup.titleOfSelectedItem.length) [NSUserDefaults.standardUserDefaults setObject:@{@"id":keyboard,@"title":popup.titleOfSelectedItem} forKey:@"HaoGouKeyboardLayoutSelection"];
    }
    // 原 action 只改内存并通知输入进程；设置独立打开或原生回读时也须保留已提交的值。
    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
    ((void(*)(id,SEL))objc_msgSend)(config,sel_registerName("saveConfig"));
}
static void ReloadKeyboardControls(id self,SEL selector) {
    ((void(*)(id,SEL))OriginalKeyboardReload)(self,selector);
    id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
    NSString *identifier=((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),@"keyboardSelected");
    if (!identifier.length) return;
    CFArrayRef sources=TISCreateInputSourceList((__bridge CFDictionaryRef)@{(__bridge NSString *)kTISPropertyInputSourceID:identifier},true);
    if (sources && CFArrayGetCount(sources)) {
        NSMutableArray *titles=[NSMutableArray array];
        for (CFIndex index=0;index<CFArrayGetCount(sources);index++) {
            NSString *title=(__bridge NSString *)TISGetInputSourceProperty((TISInputSourceRef)CFArrayGetValueAtIndex(sources,index),kTISPropertyLocalizedName);
            if (title.length) [titles addObject:title];
        }
        NSDictionary *selection=[NSUserDefaults.standardUserDefaults dictionaryForKey:@"HaoGouKeyboardLayoutSelection"];
        NSString *title=[selection[@"id"] isEqual:identifier] && [titles containsObject:selection[@"title"]]?selection[@"title"]:titles.firstObject;
        NSPopUpButton *popup=Object(self,"m_keyboardButton");
        // 重载回显必须保留原菜单项；直接改名会污染下一次选择。
        if (title.length && popup.selectedItem && ![popup.titleOfSelectedItem isEqual:title]) {
            NSMenuItem *match=[popup itemWithTitle:title];
            if (match) [popup selectItem:match];
            else for (NSMenuItem *parent in popup.itemArray) {
                match=[parent.submenu itemWithTitle:title];
                if (match) {
                    // 只恢复原生常用区的显示副本；重载不得再次保存或广播设置。
                    for (NSMenuItem *recent in popup.itemArray) {
                        if (recent.hasSubmenu || recent.action!=match.action || recent.target!=match.target) continue;
                        NSInteger index=[popup.menu indexOfItem:recent];
                        [popup.menu removeItem:recent];
                        if (index<popup.numberOfItems && [popup itemAtIndex:index].separatorItem) [popup removeItemAtIndex:index];
                        if (index>0 && [popup itemAtIndex:index-1].separatorItem) [popup removeItemAtIndex:index-1];
                    }
                    NSInteger index=[popup.menu indexOfItem:parent];
                    NSMenuItem *display=[match copy];
                    [popup.menu insertItem:NSMenuItem.separatorItem atIndex:index];
                    [popup.menu insertItem:display atIndex:index+1];
                    [popup.menu insertItem:NSMenuItem.separatorItem atIndex:index+2];
                    [popup selectItem:display];
                    break;
                }
            }
        }
    }
    if (sources) CFRelease(sources);
}
static void LoadPreferencesNib(id self,SEL selector,NSString *name,NSDictionary *arguments) {
    if (![name isEqual:@"SGPreferences"]) {
        ((void(*)(id,SEL,id,id))OriginalLoadPreferencesNib)(self,selector,name,arguments);return;
    }
    if (ActiveSettingsController || LoadingNativePreferences) return;
    NSMutableDictionary *info=Object(self,"userInfo");
    info[name]=[arguments mutableCopy] ?: [NSMutableDictionary dictionary];
    // SwiftUI 外壳不持有原生 nib 的对象；显式保留整组对象，避免隐藏页和 sheet 随窗口生命周期释放。
    NSArray *objects=nil;
    LoadingNativePreferences=YES;
    @try {
        if ([NSBundle.mainBundle loadNibNamed:name owner:NSApp topLevelObjects:&objects]) NativePreferenceObjects=objects;
    } @finally {LoadingNativePreferences=NO;}
    dispatch_async(dispatch_get_main_queue(),^{
        OpenRequestedTab(HasExplicitOpenRequest?RequestedTab:[NSProcessInfo.processInfo.environment[@"SGOFF_SETTINGS_TAB"] isEqual:@"0"]?0:1);
    });
}
// 新外观的按钮铺满自身边框，原 nib 里首尾相接的一排按钮会连成一片；按自然宽度右对齐，留出间距。
static void SpreadSheetButtons(NSView *root) {
    NSMutableArray<NSButton *> *buttons=[NSMutableArray array];
    for (NSView *view in root.subviews) {
        if ([view isKindOfClass:NSButton.class] && !view.hidden && ((NSButton *)view).bezelStyle==NSBezelStylePush) [buttons addObject:(NSButton *)view];
        else SpreadSheetButtons(view);
    }
    [buttons sortUsingComparator:^NSComparisonResult(NSButton *a,NSButton *b){ return [@(NSMinX(a.frame)) compare:@(NSMinX(b.frame))]; }];
    while (buttons.count) {
        NSButton *first=buttons.firstObject;
        NSMutableArray<NSButton *> *row=[NSMutableArray array];
        for (NSButton *button in buttons) if (fabs(NSMidY(button.frame)-NSMidY(first.frame))<3) [row addObject:button];
        [buttons removeObjectsInArray:row];
        BOOL crowded=NO;
        for (NSUInteger i=1;i<row.count;i++) crowded|=NSMinX(row[i].frame)-NSMaxX(row[i-1].frame)<4;
        if (!crowded) continue;
        // 左边的其他控件（如加减按钮）不能被压到；右边与上方横跨整行的控件（如表格）对齐。
        CGFloat limit=0,right=NSMaxX(row.lastObject.frame);
        for (NSView *view in root.subviews) if (![row containsObject:view] && !view.hidden && NSMaxX(view.frame)<=NSMinX(first.frame)+1
            && NSMaxY(view.frame)>NSMinY(first.frame) && NSMinY(view.frame)<NSMaxY(first.frame)) limit=MAX(limit,NSMaxX(view.frame)+12);
        for (NSView *view in root.subviews) if (![row containsObject:view] && !view.hidden && NSMinX(view.frame)<=NSMinX(first.frame)
            && NSMaxX(view.frame)<right && NSMaxX(view.frame)>right-24) right=NSMaxX(view.frame);
        for (CGFloat minimum:{64.,0.}) {
            CGFloat total=-8;
            for (NSButton *button in row) total+=MAX(ceil(button.intrinsicContentSize.width),minimum)+8;
            if (right-total<limit) continue;
            CGFloat x=right-total;
            for (NSButton *button in row) {
                CGFloat width=MAX(ceil(button.intrinsicContentSize.width),minimum);
                [button setFrame:NSMakeRect(x,NSMinY(button.frame),width,NSHeight(button.frame))];
                x+=width+8;
            }
            break;
        }
    }
}
// 双拼方案图是浅底位图，运行时转深色效果差；两种外观都把它切成圆角，当作浅色底板放在弹窗里。
static void RoundSheetImages(NSView *root) {
    for (NSView *view in root.subviews) {
        if (![view isKindOfClass:NSImageView.class]) { RoundSheetImages(view);continue; }
        NSImageView *image=(NSImageView *)view;
        if (image.image.size.width<200) continue;
        CGImageRef bitmap=[image.image CGImageForProposedRect:nil context:nil hints:nil];
        NSColor *paper=bitmap?[[[NSBitmapImageRep alloc] initWithCGImage:bitmap] colorAtX:1 y:1]:nil;
        image.wantsLayer=YES;
        image.layer.backgroundColor=paper.CGColor;
        image.layer.cornerRadius=8;
        image.layer.masksToBounds=YES;
    }
}
static void BeginSettingsSheet(id self,SEL selector,NSWindow *sheet,NSWindow *parent,id delegate,SEL end,void *context) {
    if (![parent.identifier isEqual:@"HaoGouSettingsUI"]) {
        ((void(*)(id,SEL,id,id,id,SEL,void *))OriginalBeginSheet)(self,selector,sheet,parent,delegate,end,context);return;
    }
    if (!sheet || parent.attachedSheet) return;
    SpreadSheetButtons(sheet.contentView);
    RoundSheetImages(sheet.contentView);
    [parent beginSheet:sheet completionHandler:^(NSModalResponse response){
        if (delegate && end) ((void(*)(id,SEL,id,NSInteger,void *))objc_msgSend)(delegate,end,sheet,response,context);
    }];
}
static void RegisterLocalProviders(id self, SEL selector) {
    ((void(*)(id,SEL))OriginalRegisterProviders)(self,selector);
    for (const char *setter : {"setNetworkProvider:","setStatisticsProvider:","setScookieProvider:","setSogouServicesProvider:"}) Void(self,setter,nil);
}
static NSRect FixedAnimationRect(id self,SEL selector,NSRect content) {
    NSRect frame=((NSRect(*)(id,SEL,NSRect))OriginalAnimationRect)(self,selector,content);
    NSWindow *panel=Object(self,"m_panel");
    return panel?panel.frame:frame;
}
static void SetSettingsFrame(id object,SEL selector,NSRect frame,BOOL display,BOOL animate) {
    BOOL settings=object==Object(ActiveSettingsController,"m_panel");
    ((void(*)(id,SEL,NSRect,BOOL,BOOL))OriginalAnimatedFrame)(object,selector,frame,display,settings?NO:animate);
}
static void ZoomSettingsWindow(id object,SEL selector,id sender) {
    if (object!=Object(ActiveSettingsController,"m_panel")) ((void(*)(id,SEL,id))OriginalZoom)(object,selector,sender);
}
static void SetSettingsLevel(id object,SEL selector,NSWindowLevel level) {
    if (object==Object(ActiveSettingsController,"m_panel")) {
        id settings=objc_getAssociatedObject(ActiveSettingsController,&InterfaceSettingsKey);
        if (settings) level=((BOOL(*)(id,SEL))objc_msgSend)(settings,sel_registerName("pinned"))?NSFloatingWindowLevel:NSNormalWindowLevel;
    }
    ((void(*)(id,SEL,NSWindowLevel))OriginalWindowLevel)(object,selector,level);
}

static BOOL NoncoreText(NSString *text) {
    for (NSString *word in @[@"语音",@"斗图",@"表情",@"手写",@"截图",@"OCR",@"图片转文字",@"文字识别",@"翻译",@"通讯录",@"皮肤商城",@"随机换肤",@"更多皮肤",@"云候选",@"云输入",@"云计算",@"检查更新",@"版本更新",@"自动更新",@"升级提醒",@"升级提示",@"皮肤推荐",@"推荐皮肤",@"跨设备",@"账号",@"帐号",@"登录",@"同步",@"反馈",@"官网",@"知乎",@"访问权限",@"辅助功能授权"])
        if ([text containsString:word]) return YES;
    return NO;
}
static BOOL NoncoreAction(SEL selector) {
    if (!selector) return NO;
    NSString *name=NSStringFromSelector(selector);
    for (NSString *word in @[@"speech",@"emoji",@"picface",@"handwriting",@"ocr",@"skinsegmentedctrlclick",@"contact",@"contanc",@"contance"]) if ([name.lowercaseString containsString:word]) return YES;
    static NSSet *actions;
    static dispatch_once_t once;
    dispatch_once(&once,^{actions=[NSSet setWithArray:@[
        @"setSpeechStatusItemState:",@"setPicFaceStatusItemState:",@"setShopStatusItemState:",
        @"setKeyEnableZhihu:",@"changeZhihu:",@"onClickEnableAccsAuth:",
        @"setKeyEmojiSwitch:",@"setKeySpeechSwitch:",@"setKeyPicFaceSwitch:",@"setKeyHandWritingSwitch:",@"setKeyOCRSwitch:",
        @"setCloudStatusState:",@"setEmojiStatusState:",@"setTextFaceStatusState:",
        @"setVersionUpdateNotice:",@"skinRecommendNotice:",@"moreSkin:",@"randomSkinChangeAction:"
    ]];});
    return [actions containsObject:name];
}
static void PruneView(NSView *view) {
    for (NSView *child in [view.subviews copy]) {
        NSString *text=@"";
        if ([child isKindOfClass:[NSButton class]]) text=[(NSButton *)child title] ?: @"";
        if ([child isKindOfClass:[NSTextField class]] && ![(NSTextField *)child isEditable]) text=[(NSTextField *)child stringValue] ?: @"";
        BOOL remove=NoncoreText(text) || [text isEqualToString:@"输入速度"];
        if ([child isKindOfClass:[NSControl class]]) remove|=NoncoreAction([(NSControl *)child action]);
        if ([child isKindOfClass:[NSPopUpButton class]]) for (NSMenuItem *item in [(NSPopUpButton *)child itemArray]) remove|=NoncoreAction(item.action);
        if (remove) { child.hidden=YES; if ([child isKindOfClass:[NSControl class]]) [(NSControl *)child setEnabled:NO]; }
        PruneView(child);
    }
}
static void PruneWindows(void) {
    for (NSWindow *window in NSApp.windows) {
        // 新设置界面自管标题和内容，不参与旧界面的改名与裁剪。
        if ([window.identifier isEqual:@"HaoGouSettingsUI"]) continue;
        if (window.toolbar) {
            window.title=[HAOGOU_DISPLAY_NAME stringByAppendingString:@"设置"];
            window.toolbar.allowsUserCustomization=NO;
        }
        PruneView(window.contentView);
    }
}
static void PruneAppearance(id controller) {
    id keys=Object(controller,"m_controllerKeyPress");
    for (const char *getter : {"m_keyEmojiSwitchBtn","m_keySpeechSwitchBtn","m_keySpeechSwitchTextField","m_keyPicFaceSwitchBtn","m_keyHandWritingSwitchBtn","keyScreenshotSwitchBtn","keyOCRSwitchBtn"}) {
        NSView *view=Object(keys,getter);
        if ([view isKindOfClass:[NSView class]]) view.hidden=YES;
    }
    id facade=Object(controller,"m_controllerFacadeSet");
    NSView *gallery=Object(facade,"skinBgView");
    if ([gallery isKindOfClass:[NSView class]]) gallery.hidden=YES;
    NSView *preview=Object(facade,"m_skinPreView");
    if ([preview isKindOfClass:[NSView class]]) preview.hidden=YES;
    NSTableView *table=Object(facade,"m_skinTableView");
    if ([table isKindOfClass:[NSTableView class]]) table.enclosingScrollView.hidden=YES;
}

@interface HaoGouInterfaceSettings : NSObject
@property(strong) NSPopUpButton *windowChoices;
@property(strong) NSTextField *heading;
@property(strong) NSTextField *windowLabel;
@property BOOL pinned;
@property(strong) NSTextField *status;
@property(strong) NSTextField *guardHeading;
@property(strong) NSButton *guardButton;
@property(strong) NSTextField *backupHeading;
@property(strong) NSButton *backupButton;
- (void)changeWindowMode:(id)sender;
- (void)openGuardSettings:(id)sender;
- (void)openBackup:(id)sender;
@end
static NSDictionary *WindowPreferences(void) {
    return [NSDictionary dictionaryWithContentsOfFile:[ProfileRoot() stringByAppendingPathComponent:@"LocalWindowPreferences.plist"]] ?: @{};
}
static void ApplyWindowMode(NSWindow *panel,BOOL pinned) {
    panel.hidesOnDeactivate=NO;
    if ([panel isKindOfClass:NSPanel.class]) [(NSPanel *)panel setFloatingPanel:NO];
    panel.level=pinned?NSFloatingWindowLevel:NSNormalWindowLevel;
}
@implementation HaoGouInterfaceSettings
- (instancetype)init {
    self=[super init];
    if (self) {
        self.heading=[NSTextField labelWithString:@"界面与窗口"];
        self.heading.frame=NSMakeRect(0,0,104,18);self.heading.font=[NSFont boldSystemFontOfSize:12];
        self.windowLabel=[NSTextField labelWithString:@"设置窗口"];
        self.windowLabel.frame=NSMakeRect(0,0,92,18);self.windowLabel.font=[NSFont systemFontOfSize:12];
        self.windowChoices=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,156,26) pullsDown:NO];
        [self.windowChoices addItemsWithTitles:@[@"普通窗口",@"置顶"]];
        self.windowChoices.identifier=@"haogouWindowMode";
        self.pinned=[WindowPreferences()[@"pinned"] boolValue];
        [self.windowChoices selectItemAtIndex:self.pinned?1:0];
        self.windowChoices.target=self;self.windowChoices.action=@selector(changeWindowMode:);
        self.status=[NSTextField labelWithString:@""];
        self.status.frame=NSMakeRect(0,0,300,18); self.status.font=self.windowLabel.font;
        self.status.identifier=@"haogouInterfaceSaveStatus";self.status.hidden=YES;
        self.status.textColor=NSColor.systemRedColor;
        self.guardHeading=[NSTextField labelWithString:@"输入源保持"];
        self.guardHeading.frame=NSMakeRect(0,0,104,18);self.guardHeading.font=self.heading.font;
        self.guardButton=[NSButton buttonWithTitle:@"按应用设置…" target:self action:@selector(openGuardSettings:)];
        self.guardButton.frame=NSMakeRect(0,0,156,26);self.guardButton.identifier=@"haogouInputSourceGuard";
        self.backupHeading=[NSTextField labelWithString:@"用户数据"];
        self.backupHeading.frame=NSMakeRect(0,0,104,18);self.backupHeading.font=self.heading.font;
        self.backupButton=[NSButton buttonWithTitle:@"备份与恢复…" target:self action:@selector(openBackup:)];
        self.backupButton.frame=NSMakeRect(0,0,156,26);self.backupButton.identifier=@"haogouDataBackup";
    }
    return self;
}
- (void)openGuardSettings:(id)sender {
    __weak HaoGouInterfaceSettings *weakSelf=self;
    HaoGouOpenGuardSettings(^(NSError *error){
        if (!error) return;
        HaoGouInterfaceSettings *settings=weakSelf;
        if (!settings) return;
        settings.status.stringValue=@"无法打开输入源保持设置";settings.status.hidden=NO;
        NSNumber *page=objc_getAssociatedObject(Object(ActiveSettingsController,"m_panel"),&CurrentPageKey);
        if (page.integerValue==1 && objc_getAssociatedObject(ActiveSettingsController,&InterfaceSettingsKey)==settings) ArrangePage(ActiveSettingsController,1,NO);
    });
}
- (void)openBackup:(id)sender {
    self.backupButton.enabled=NO;
    HaoGouPrefsOpenBackup(HaoGouBackupActionChoose, ^(NSString *error){
        self.backupButton.enabled=YES;
        if (error) {
            self.status.stringValue=error;
            self.status.hidden=NO;
            ArrangePage(ActiveSettingsController,1,NO);
        }
    });
}
- (void)changeWindowMode:(id)sender {
    BOOL pinned=self.windowChoices.indexOfSelectedItem==1;
    NSString *path=[ProfileRoot() stringByAppendingPathComponent:@"LocalWindowPreferences.plist"];
    NSError *error=nil;
    BOOL saved=[@{@"pinned":@(pinned)} writeToURL:[NSURL fileURLWithPath:path] error:&error];
    self.status.stringValue=saved?@"":@"窗口模式未保存";
    self.status.hidden=saved;
    if (saved) {self.pinned=pinned;ApplyWindowMode(Object(ActiveSettingsController,"m_panel"),pinned);}
    else [self.windowChoices selectItemAtIndex:self.pinned?1:0];
    NSNumber *page=objc_getAssociatedObject(Object(ActiveSettingsController,"m_panel"),&CurrentPageKey);
    if (page.integerValue==1) ArrangePage(ActiveSettingsController,1,NO);
}
@end

static void RequestStatistics(void) {
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".requestLocalStatistics"] object:nil];
}
// 字数快照：今日、累计、安装日期和每日历史，当天的实时字数并入历史。统计文件缺失或格式不对时返回空字典。
static NSDictionary *StatisticsSnapshot(void) {
    NSString *path=[ProfileRoot() stringByAppendingPathComponent:@"LocalInputStatistics.plist"];
    NSDictionary *snapshot=[NSDictionary dictionaryWithContentsOfFile:path];
    NSNumber *total=snapshot[@"total"], *today=snapshot[@"today"];
    if (![total isKindOfClass:[NSNumber class]] || ![today isKindOfClass:[NSNumber class]]) return @{};
    if (![snapshot[@"day"] isEqualToString:HaoGouStatisticsDayKey(NSDate.date)]) today=@0;
    NSDictionary *history=[NSDictionary dictionaryWithContentsOfFile:HaoGouStatisticsHistoryPath(path)];
    NSDate *installed=[history[@"installedAt"] isKindOfClass:NSDate.class]?history[@"installedAt"]:nil;
    NSMutableDictionary *daily=[history[@"daily"] isKindOfClass:NSDictionary.class]?[history[@"daily"] mutableCopy]:[NSMutableDictionary dictionary];
    NSString *snapshotDay=snapshot[@"day"];
    NSNumber *historicalCount=HaoGouStatisticsValidDay(snapshotDay)?daily[snapshotDay]:nil;
    if(HaoGouStatisticsValidDay(snapshotDay) &&
       (![historicalCount isKindOfClass:NSNumber.class] || [snapshot[@"today"] compare:historicalCount]==NSOrderedDescending))
        daily[snapshotDay]=snapshot[@"today"];
    NSMutableDictionary *result=[@{@"today":today,@"total":total,@"daily":daily} mutableCopy];
    if (installed) result[@"installedAt"]=installed;
    return result;
}

@interface SGOfflineStatisticsView : NSView
@property(strong) NSTextField *today;
@property(strong) NSTextField *total;
@property(strong) NSTextField *status;
@property BOOL saveFailed;
@property(strong) NSTextField *heading;
@property(strong) NSTextField *todayLabel;
@property(strong) NSTextField *totalLabel;
@property(strong) NSTextField *footnote;
@property(strong) HaoGouStatisticsHeatmap *heatmap;
- (void)refresh;
@end
@implementation SGOfflineStatisticsView
- (NSTextField *)label:(NSString *)text frame:(NSRect)frame size:(CGFloat)size {
    NSTextField *field=[NSTextField labelWithString:text];
    field.frame=frame; field.font=[NSFont systemFontOfSize:size];
    field.textColor=NSColor.labelColor;
    [self addSubview:field]; return field;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self=[super initWithFrame:frame];
    if (self) {
        self.heading=[self label:@"本地字数统计" frame:NSZeroRect size:22];
        self.todayLabel=[self label:@"今日输入" frame:NSZeroRect size:13];
        self.totalLabel=[self label:@"累计输入" frame:NSZeroRect size:13];
        self.today=[self label:@"—" frame:NSZeroRect size:40];
        self.total=[self label:@"—" frame:NSZeroRect size:40];
        self.today.font=[NSFont monospacedDigitSystemFontOfSize:40 weight:NSFontWeightMedium];
        self.total.font=self.today.font;
        self.footnote=[self label:@"安装于：—" frame:NSZeroRect size:11];
        self.footnote.textColor=NSColor.secondaryLabelColor;
        self.heatmap=[[HaoGouStatisticsHeatmap alloc] initWithFrame:NSZeroRect];
        [self addSubview:self.heatmap];
        self.status=[self label:@"切换到好狗输入法后更新。" frame:NSZeroRect size:12];
        self.status.textColor=NSColor.secondaryLabelColor;
        __weak SGOfflineStatisticsView *weakSelf=self;
        id observer=[[NSDistributedNotificationCenter defaultCenter] addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".statisticsSaveStatus"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            weakSelf.saveFailed=![note.userInfo[@"saved"] boolValue];
            if (weakSelf.saveFailed) {weakSelf.status.hidden=NO;weakSelf.status.stringValue=@"字数暂未保存，请检查磁盘空间和数据目录权限。";}
            else [weakSelf refresh];
        }];
        objc_setAssociatedObject(self,&SaveStatusObserverKey,observer,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self refresh];
        self.needsLayout=YES;
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat width=self.bounds.size.width,height=self.bounds.size.height;
    CGFloat margin=28,column=(width-2*margin-28)/2,right=margin+column+28;
    // 新设置窗口的标题栏已显示页名，隐藏标题后内容整体上移。
    if (self.heading.hidden) height+=StatisticsHeadingHeight;
    self.heading.frame=NSMakeRect(margin,height-50,width-2*margin,30);
    self.todayLabel.frame=NSMakeRect(margin,height-100,column,22);
    self.totalLabel.frame=NSMakeRect(right,height-100,column,22);
    self.today.frame=NSMakeRect(margin,height-151,column,48);
    self.total.frame=NSMakeRect(right,height-151,column,48);
    CGFloat chartHeight=HaoGouStatisticsHeatmapHeight(width-2*margin);
    self.heatmap.frame=NSMakeRect(margin,height-160-chartHeight,width-2*margin,chartHeight);
    self.footnote.frame=NSMakeRect(margin,height-186-chartHeight,width-2*margin,20);
    self.status.frame=NSMakeRect(margin,height-208-chartHeight,width-2*margin,20);
    HaoGouFitNumber(self.today,self.today.stringValue);
    HaoGouFitNumber(self.total,self.total.stringValue);
}
- (void)dealloc {
    id observer=objc_getAssociatedObject(self,&SaveStatusObserverKey);
    if (observer) [[NSDistributedNotificationCenter defaultCenter] removeObserver:observer];
}
- (void)refresh {
    if (BackupWindow) return;
    RequestStatistics();
    NSDictionary *snapshot=StatisticsSnapshot();
    if (!snapshot.count) return;
    NSNumberFormatter *number=[NSNumberFormatter new]; number.numberStyle=NSNumberFormatterDecimalStyle;
    HaoGouFitNumber(self.today,[number stringFromNumber:snapshot[@"today"]]);
    HaoGouFitNumber(self.total,[number stringFromNumber:snapshot[@"total"]]);
    NSDate *installed=snapshot[@"installedAt"];
    if(installed){
        NSDateFormatter *format=[NSDateFormatter new];format.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"zh_CN"];
        format.calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];format.dateFormat=@"yyyy年M月d日";
        self.footnote.stringValue=[NSString stringWithFormat:@"安装于：%@",[format stringFromDate:installed]];
    }
    [self.heatmap updateDaily:snapshot[@"daily"] installationDate:installed now:NSDate.date];
    self.status.hidden=!self.saveFailed;
    if(self.saveFailed)self.status.stringValue=@"字数暂未保存，请检查磁盘空间和数据目录权限。";
}
@end

static NSString *Text(NSView *view) {
    NSString *text=[view isKindOfClass:NSButton.class]?[(NSButton *)view title]:[view isKindOfClass:NSTextField.class]?[(NSTextField *)view stringValue]:@"";
    return [[[text stringByReplacingOccurrencesOfString:@"：" withString:@""] stringByReplacingOccurrencesOfString:@":" withString:@""] stringByReplacingOccurrencesOfString:@" " withString:@""];
}
static NSView *Label(NSView *root,NSString *title) {
    for (NSView *view in root.subviews) if (!view.hidden && [Text(view) isEqual:title]) return view;
    return nil;
}
static NSView *Action(NSView *root,const char *name) {
    for (NSView *view in root.subviews) if (!view.hidden && [view isKindOfClass:NSControl.class] && [(NSControl *)view action]==sel_registerName(name)) return view;
    return nil;
}
static NSRect OriginalFrame(NSView *root,NSView *view) {
    if (!view) return NSZeroRect;
    NSMapTable *frames=objc_getAssociatedObject(root,&OriginalFramesKey);
    return [[frames objectForKey:view] rectValue];
}
static NSView *Popup(NSView *root,NSString *title) {
    if ([title isEqual:@"输入态提示"]) {
        for (NSView *view in root.subviews) if (!view.hidden && [view isKindOfClass:NSPopUpButton.class] && [[(NSPopUpButton *)view itemTitles] containsObject:@"横幅式"]) return view;
    }
    NSView *label=Label(root,title),*best=nil;
    if (!label) return nil;
    NSRect origin=OriginalFrame(root,label);
    CGFloat distance=CGFLOAT_MAX;
    for (NSView *view in root.subviews) if (!view.hidden && [view isKindOfClass:NSPopUpButton.class]) {
        NSRect frame=OriginalFrame(root,view);
        CGFloat delta=fabs(NSMidY(frame)-NSMidY(origin));
        if (NSMinX(frame)>NSMinX(origin)+20 && delta<10 && delta<distance) {best=view;distance=delta;}
    }
    return best;
}
static void Row(NSMutableArray *rows,NSView *heading,std::initializer_list<NSView *> cells,BOOL section=NO,CGFloat minimumHeight=24) {
    NSMutableArray *views=[NSMutableArray array];
    for (NSView *view:cells) if (view) [views addObject:view];
    if (views.count) [rows addObject:@{@"heading":heading ?: NSNull.null,@"cells":views,@"section":@(section),@"minimum_height":@(minimumHeight)}];
}
static CGFloat CompactNativePage(NSView *root,NSInteger index,CGFloat width,CGFloat minimumHeight) {
    NSMapTable *frames=objc_getAssociatedObject(root,&OriginalFramesKey);
    if (!frames) {
        frames=[NSMapTable strongToStrongObjectsMapTable];
        objc_setAssociatedObject(root,&OriginalFramesKey,frames,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (NSView *view in root.subviews) if (![frames objectForKey:view]) [frames setObject:[NSValue valueWithRect:view.frame] forKey:view];
    NSMutableArray *rows=[NSMutableArray array];
    if (index==1) {
        HaoGouInterfaceSettings *settings=objc_getAssociatedObject(ActiveSettingsController,&InterfaceSettingsKey);
        if (settings) {
            Row(rows,settings.heading,{settings.windowLabel,settings.windowChoices},NO,34);
            Row(rows,settings.guardHeading,{settings.guardButton},YES,34);
            Row(rows,settings.backupHeading,{settings.backupButton},YES,34);
            if (!settings.status.hidden) Row(rows,nil,{settings.status});
        }
        Row(rows,Label(root,@"默认状态"),{Label(root,@"中英文"),Popup(root,@"中英文")},settings!=nil);
        Row(rows,nil,{Label(root,@"简繁体"),Popup(root,@"简繁体")});
        Row(rows,nil,{Label(root,@"全半角"),Popup(root,@"全半角")});
        Row(rows,Label(root,@"状态栏提示"),{Action(root,"setStatusItemState:")},YES);
        Row(rows,nil,{Label(root,@"输入统计"),Label(root,@"累计输入"),Label(root,@"今日输入")});
        NSView *preview=nil;
        for (NSView *view in root.subviews) if (!view.hidden && ![view isKindOfClass:NSControl.class] && OriginalFrame(root,view).size.width>300 && OriginalFrame(root,view).size.height<50) preview=view;
        Row(rows,nil,{preview});
        Row(rows,Label(root,@"桌面状态栏"),{Action(root,"setStatusBarState:"),Label(root,@"状态栏不透明度"),Action(root,"stausBarAlpahChangeAction:")});
        Row(rows,Label(root,@"输入态提示"),{Popup(root,@"输入态提示")});
        Row(rows,Label(root,@"输入习惯"),{Action(root,"setRadio_PinYinMode:"),Action(root,"shuangPinSet:")},YES);
        Row(rows,nil,{Action(root,"setSuperJianPin:"),Action(root,"setShuangPin_Use_QuanPin:")});
        Row(rows,nil,{Action(root,"setCnUseCnSymbol:"),Action(root,"setCnUseEnSymbalApps:")});
        Row(rows,nil,{Action(root,"setAutoSpaces:")});
        Row(rows,nil,{Action(root,"setAddressInBrower:")});
        Row(rows,nil,{Action(root,"setAllowedHideInline:"),Action(root,"setHideInlineApps:")});
        Row(rows,Label(root,@"符号设置"),{Action(root,"setPunctuationMatch:")},YES);
        Row(rows,nil,{Action(root,"setUserSymbolSubsitute:"),Action(root,"manageSymbolSubsitute:")});
        Row(rows,nil,{Action(root,"smartChangePunctation:"),Action(root,"checkSmartPunctDetail:")});
    } else if (index==2) {
        Row(rows,Label(root,@"状态切换"),{Label(root,@"中英文"),Popup(root,@"中英文")});
        for (NSString *title in @[@"简繁体",@"全半角",@"中英文标点"]) Row(rows,nil,{Label(root,title),Popup(root,title)});
        Row(rows,Label(root,@"候选翻页"),{Label(root,@"逗号句号")},YES);
        for (NSString *title in @[@"减号等号",@"中括号",@"tab/⇧tab"]) Row(rows,nil,{Label(root,title)});
        Row(rows,nil,{Label(root,@"上下方向键"),Label(root,@"(卷轴模式下默认开启)")});
        Row(rows,Label(root,@"快捷功能"),{Label(root,@"英文输入法"),Popup(root,@"英文输入法")},YES);
        Row(rows,nil,{Label(root,@"二三候选"),Popup(root,@"二三候选")});
        Row(rows,Label(root,@"键盘布局"),{Popup(root,@"键盘布局")},YES);
    } else {
        Row(rows,Label(root,@"智能输入"),{Action(root,"setContextAware:")});
        for (const char *name:{"setSplitInptState:","setEnableVMode:","setLearnFrequency:","setLearnNewWord:","setCompositeWord:","setTableFilter:"}) Row(rows,nil,{Action(root,name)});
        Row(rows,nil,{Action(root,"setUseMoHuPY:"),Action(root,"manageMoHuPY:")});
        Row(rows,nil,{Action(root,"set_AutoEngMode:"),Action(root,"showAutoEngSetPanel:")});
        Row(rows,Label(root,@"输入扩展"),{Action(root,"setUseAbbr:"),Action(root,"manageAbbrs:")},YES);
        Row(rows,nil,{Action(root,"setSystemAbbr:")});
        Row(rows,nil,{Action(root,"setShowTouchBar:"),Action(root,"customizeTouchBar:")});
        Row(rows,Label(root,@"英文输入法"),{Action(root,"setInsertWordSpaceInEIM:")},YES);
    }
    NSMutableSet *used=[NSMutableSet set];
    NSView *footer=Label(root,@"恢复默认设置");
    for (NSDictionary *row in rows) {
        [used addObjectsFromArray:row[@"cells"]];
        if (row[@"heading"]!=NSNull.null) [used addObject:row[@"heading"]];
    }
    for (NSView *view in root.subviews) if (!view.hidden && [view isKindOfClass:NSControl.class] && view!=footer && ![used containsObject:view]) Row(rows,nil,{view},YES);
    CGFloat naturalHeight=36;
    for (NSDictionary *row in rows) {
        CGFloat height=[row[@"minimum_height"] doubleValue];
        for (NSView *view in row[@"cells"]) height=MAX(height,OriginalFrame(root,view).size.height);
        naturalHeight+=height+2+([row[@"section"] boolValue]?10:0);
    }
    if (footer) naturalHeight+=44;
    CGFloat height=MAX(naturalHeight,minimumHeight),top=height-20,left=MAX(24,MIN(80,(width-492)/2)),content=left+116;
    [NSLayoutConstraint deactivateConstraints:root.constraints];
    root.autoresizesSubviews=NO;root.frame=NSMakeRect(0,0,width,height);
    for (NSDictionary *row in rows) {
        CGFloat rowHeight=[row[@"minimum_height"] doubleValue];
        for (NSView *view in row[@"cells"]) rowHeight=MAX(rowHeight,OriginalFrame(root,view).size.height);
        if ([row[@"section"] boolValue]) top-=10;
        NSView *heading=row[@"heading"]==NSNull.null?nil:row[@"heading"];
        heading.frame=NSMakeRect(left,top-(rowHeight+18)/2,104,18);
        if ([heading isKindOfClass:NSTextField.class]) [(NSTextField *)heading setAlignment:NSTextAlignmentLeft];
        CGFloat x=content;
        BOOL form=[row[@"cells"] count]==2 && [row[@"cells"][0] isKindOfClass:NSTextField.class] && [row[@"cells"][1] isKindOfClass:NSPopUpButton.class];
        for (NSView *view in row[@"cells"]) {
            NSSize size=OriginalFrame(root,view).size;
            if (form && view==row[@"cells"][0]) size.width=92;
            view.translatesAutoresizingMaskIntoConstraints=YES;view.autoresizingMask=NSViewNotSizable;
            view.frame=NSMakeRect(x,top-(rowHeight+size.height)/2,size.width,size.height);
            x+=size.width+8;
        }
        top-=rowHeight+2;
    }
    if (footer) footer.frame=NSMakeRect(width-24-OriginalFrame(root,footer).size.width,height-naturalHeight+16,OriginalFrame(root,footer).size.width,32);
    for (NSView *view in root.subviews) if (!view.hidden && [view isKindOfClass:NSTextField.class] && ![view.identifier isEqual:@"haogouInterfaceSaveStatus"]) [(NSTextField *)view setTextColor:[(NSTextField *)view font].pointSize<=11?NSColor.secondaryLabelColor:NSColor.labelColor];
    return naturalHeight;
}
static NSView *NativePage(id controller,NSInteger index) {
    if (index==2) return Object(controller,"m_viewkeyPress");
    if (index==3) return Object(controller,"m_viewadvance");
    return Object(Object(controller,"commonViewViewController"),"view");
}
static NSImage *StatisticsToolbarImage(BOOL selected) {
    NSImage *image=[NSImage imageWithSystemSymbolName:@"chart.bar" accessibilityDescription:@"字数统计"];
    NSColor *color=[(selected?NSColor.controlAccentColor:NSColor.secondaryLabelColor) colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    NSImageSymbolConfiguration *configuration=[NSImageSymbolConfiguration configurationWithPointSize:20 weight:NSFontWeightRegular];
    configuration=[configuration configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[color]]];
    image=[image imageWithSymbolConfiguration:configuration];
    [image setTemplate:NO];
    return image;
}
static void SyncToolbarSelection(id controller,NSInteger index) {
    NSToolbar *toolbar=Object(controller,"m_toolbar");
    if (index<0 || index>3 || index>=toolbar.items.count) return;
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("refreshToolbaritemWillSwitchToIndex:"),index);
    NSToolbarItem *statistics=Object(controller,"itemUser");
    NSWindow *panel=Object(controller,"m_panel");
    [panel.effectiveAppearance performAsCurrentDrawingAppearance:^{statistics.image=StatisticsToolbarImage(index==0);}];
    toolbar.selectedItemIdentifier=toolbar.items[index].itemIdentifier;
}
static void ArrangePage(id controller,NSInteger index,BOOL resetScroll) {
    NSWindow *panel=Object(controller,"m_panel");
    if (!panel) return;
    NSView *document=index==0?objc_getAssociatedObject(controller,&StatisticsViewKey):NativePage(controller,index);
    if (!document) return;
    NSScrollView *scroll=objc_getAssociatedObject(panel,&ViewportKey);
    if (!scroll) {
        scroll=[[NSScrollView alloc] initWithFrame:panel.contentView.bounds];
        scroll.hasVerticalScroller=YES;scroll.autohidesScrollers=YES;scroll.scrollerStyle=NSScrollerStyleOverlay;
        scroll.drawsBackground=NO;scroll.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
        objc_setAssociatedObject(panel,&ViewportKey,scroll,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (panel.contentView!=scroll) {scroll.documentView=nil;panel.contentView=scroll;}
    CGFloat width=MAX(1,scroll.contentSize.width);
    if (index==0) document.frame=NSMakeRect(0,0,width,MAX(216+HaoGouStatisticsHeatmapHeight(width-56),scroll.contentSize.height));
    else CompactNativePage(document,index,width,scroll.contentSize.height);
    scroll.documentView=document;document.hidden=NO;document.needsLayout=YES;
    [scroll tile];
    CGFloat tiledWidth=scroll.contentSize.width;
    if (tiledWidth>0 && fabs(document.frame.size.width-tiledWidth)>.5) {
        if (index==0) document.frame=NSMakeRect(0,0,tiledWidth,MAX(216+HaoGouStatisticsHeatmapHeight(tiledWidth-56),scroll.contentSize.height));
        else CompactNativePage(document,index,tiledWidth,scroll.contentSize.height);
    }
    objc_setAssociatedObject(panel,&CurrentPageKey,@(index),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (resetScroll) {
        [scroll.contentView scrollToPoint:NSMakePoint(0,MAX(0,document.frame.size.height-scroll.contentSize.height))];
        [scroll reflectScrolledClipView:scroll.contentView];
    }
    [document layoutSubtreeIfNeeded];
    HaoGouInterfaceSettings *settings=objc_getAssociatedObject(controller,&InterfaceSettingsKey);
    if (settings) {
        BOOL pinned=settings.pinned;
        if ([panel isKindOfClass:NSPanel.class]) [(NSPanel *)panel setFloatingPanel:NO];
        panel.level=pinned?NSFloatingWindowLevel:NSNormalWindowLevel;
        panel.hidesOnDeactivate=NO;
    }
    SyncToolbarSelection(controller,index);
}
static void ShowStatistics(id controller) {
    ((void(*)(id,SEL,NSInteger))OriginalSwitchTab)(controller,sel_registerName("toolbarWillSwitchToIndex:"),1);
    SGOfflineStatisticsView *view=objc_getAssociatedObject(controller,&StatisticsViewKey);
    if (!view) {
        view=[[SGOfflineStatisticsView alloc] initWithFrame:NSMakeRect(0,0,SettingsContentWidth,410)];
        objc_setAssociatedObject(controller,&StatisticsViewKey,view,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [view refresh];PruneWindows();ArrangePage(controller,0,YES);
}
static void SwitchTab(id self, SEL selector, NSInteger index) {
    if (index<0 || index>3) return;
    NSToolbar *toolbar=Object(self,"m_toolbar");
    if (index>=toolbar.items.count) return;
    toolbar.selectedItemIdentifier=toolbar.items[index].itemIdentifier;
    if (index==0) { ShowStatistics(self); return; }
    ((void(*)(id,SEL,NSInteger))OriginalSwitchTab)(self,selector,index);
    PruneAppearance(self);
    PruneWindows();
    ArrangePage(self,index,YES);
}
static void SwitchToolbarItem(id self,SEL selector,id sender) {
    NSToolbar *toolbar=Object(self,"m_toolbar");
    NSUInteger index=[toolbar.items indexOfObjectIdenticalTo:sender];
    if (index>=4) return;
    NSWindow *panel=Object(self,"m_panel");
    NSNumber *page=objc_getAssociatedObject(panel,&CurrentPageKey);
    NSScrollView *viewport=objc_getAssociatedObject(panel,&ViewportKey);
    NSView *document=index==0?objc_getAssociatedObject(self,&StatisticsViewKey):NativePage(self,index);
    // Statistics uses the native common page for preparation, so its native index can remain 1.
    if (page && page.unsignedIntegerValue==index && document && !document.hidden &&
        panel.contentView==viewport && viewport.documentView==document) {
        SyncToolbarSelection(self,index);
        return;
    }
    SwitchTab(self,sel_registerName("toolbarWillSwitchToIndex:"),index);
}
static void RefreshTab(id self, SEL selector, int index) {
    if (BackupWindow) return;
    if (index==4 || index==5) return;
    NSToolbar *toolbar=Object(self,"m_toolbar");
    NSToolbarItem *item=Object(self,"itemUser");
    if ([toolbar.selectedItemIdentifier isEqualToString:item.itemIdentifier]) { ShowStatistics(self); return; }
    ((void(*)(id,SEL,int))OriginalRefreshTab)(self,selector,index);
    PruneAppearance(self);
    PruneWindows();
    NSInteger selected=[toolbar.items indexOfObjectPassingTest:^BOOL(NSToolbarItem *candidate,NSUInteger position,BOOL *stop){return [candidate.itemIdentifier isEqual:toolbar.selectedItemIdentifier];}];
    if (selected>=0 && selected<4) ArrangePage(self,selected,YES);
}
static void InitPage(id self, SEL selector) {
    ActiveSettingsController=self;
    ((void(*)(id,SEL))OriginalInitPage)(self,selector);
    NSToolbar *toolbar=Object(self,"m_toolbar");
    NSToolbarItem *statistics=Object(self,"itemUser");
    if ([statistics isKindOfClass:[NSToolbarItem class]]) {
        statistics.label=@"字数统计"; statistics.paletteLabel=@"字数统计"; statistics.toolTip=@"查看本地每日和累计字数";
        statistics.image=StatisticsToolbarImage(NO);
    }
    NSToolbarItem *cross=Object(self,"itemCrossDevice");
    NSToolbarItem *appearance=Object(self,"itemFacade");
    for (NSInteger i=toolbar.items.count-1;i>=0;i--) {
        NSString *identifier=toolbar.items[i].itemIdentifier;
        if ([identifier isEqualToString:cross.itemIdentifier] || [identifier isEqualToString:appearance.itemIdentifier]) [toolbar removeItemAtIndex:i];
    }
    toolbar.allowsUserCustomization=NO;
    NSWindow *panel=Object(self,"m_panel");
    if (!objc_getAssociatedObject(self,&InterfaceSettingsKey)) {
        HaoGouInterfaceSettings *settings=[HaoGouInterfaceSettings new];
        NSView *common=NativePage(self,1);
        for (NSView *view in @[settings.heading,settings.windowLabel,settings.windowChoices,settings.guardHeading,settings.guardButton,settings.backupHeading,settings.backupButton,settings.status]) [common addSubview:view];
        objc_setAssociatedObject(self,&InterfaceSettingsKey,settings,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ApplyWindowMode(panel,[WindowPreferences()[@"pinned"] boolValue]);
    // 原生设置按自己的主题项给窗口定外观；主题项已经移除，这里清掉，让旧界面也跟随系统浅色和深色。
    NSApp.appearance=nil;
    for (NSWindow *window in NSApp.windows) window.appearance=nil;
    PruneWindows();
    if (!objc_getAssociatedObject(panel,&WindowPositionObserverKey)) {
        NSString *positionKey=@"HaoGouLegacySettingsPosition";
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        NSString *savedPosition=[defaults stringForKey:positionKey];
        NSPoint topLeft=savedPosition?NSPointFromString(savedPosition):NSMakePoint(NSMinX(panel.frame),NSMaxY(panel.frame));
        panel.frameAutosaveName=@"";
        panel.styleMask=(panel.styleMask|NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable)&~NSWindowStyleMaskResizable;
        panel.collectionBehavior=(panel.collectionBehavior&~(NSWindowCollectionBehaviorFullScreenPrimary|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorFullScreenAllowsTiling))|NSWindowCollectionBehaviorFullScreenNone|NSWindowCollectionBehaviorFullScreenDisallowsTiling;
        panel.tabbingMode=NSWindowTabbingModeDisallowed;
        [panel standardWindowButton:NSWindowZoomButton].enabled=NO;
        CGFloat height=CompactNativePage(NativePage(self,1),1,SettingsContentWidth,0);
        NSRect frame=[panel frameRectForContentRect:NSMakeRect(0,0,SettingsContentWidth,height)];
        frame.origin=NSMakePoint(topLeft.x,topLeft.y-NSHeight(frame));
        [panel setFrame:HaoGouConstrainedFrame(frame,(panel.screen ?: NSScreen.mainScreen).visibleFrame) display:NO];
        panel.contentMinSize=panel.contentView.bounds.size;
        panel.contentMaxSize=panel.contentView.bounds.size;
        id observer=[[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidMoveNotification object:panel queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            NSRect frame=[(NSWindow *)note.object frame];
            [defaults setObject:NSStringFromPoint(NSMakePoint(NSMinX(frame),NSMaxY(frame))) forKey:positionKey];
        }];
        objc_setAssociatedObject(panel,&WindowPositionObserverKey,observer,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    __weak id weakController=self;
    NSTimer *timer=[NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer){
        id controller=weakController;
        if (!controller) { [timer invalidate]; return; }
        SGOfflineStatisticsView *view=objc_getAssociatedObject(controller,&StatisticsViewKey);
        if (view.window.isVisible) [view refresh];
        PruneWindows();
    }];
    objc_setAssociatedObject(self,&StatisticsTimerKey,timer,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([[NSProcessInfo processInfo].environment[@"SGOFF_SETTINGS_TAB"] isEqualToString:@"0"]) {
        SwitchTab(self,sel_registerName("toolbarWillSwitchToIndex:"),0);
    }
    NSInteger initial=[[NSProcessInfo processInfo].environment[@"SGOFF_SETTINGS_TAB"] isEqualToString:@"0"]?0:1;
    dispatch_async(dispatch_get_main_queue(),^{OpenRequestedTab(HasExplicitOpenRequest?RequestedTab:initial);});
}
static BOOL OpenRequestedTab(NSInteger index) {
    RequestedTab=index==0?0:1;
    if (LoadingNativePreferences || BackupWindow) return NO;
    EnsureSettingsEngine();
    id controller=ActiveSettingsController;
    if (!controller) {
        id delegate=NSApp.delegate;
        NSMutableDictionary *info=Object(delegate,"userInfo");
        if (![info isKindOfClass:NSMutableDictionary.class] || ![delegate respondsToSelector:sel_registerName("loadXib:args:")]) return NO;
        [info removeObjectForKey:@"SGPreferences"];
        ((void(*)(id,SEL,id,id))objc_msgSend)(delegate,sel_registerName("loadXib:args:"),@"SGPreferences",[@{@"keyPreferenceTab":@(RequestedTab).stringValue} mutableCopy]);
        controller=ActiveSettingsController;
    }
    if (!controller) return NO;
    if (NewSettingsEnabled() && ShowNewSettings(RequestedTab==0)) {
        // 统计请求只作用一次，之后重开新窗口停在用户最后看的页面。
        RequestedTab=1;
        return YES;
    }
    SwitchTab(controller,sel_registerName("toolbarWillSwitchToIndex:"),RequestedTab);
    NSWindow *panel=Object(controller,"m_panel");
    [NSApp activateIgnoringOtherApps:YES];
    [panel makeKeyAndOrderFront:nil];
    return panel.isVisible;
}
static BOOL ReopenPreferences(id self,SEL selector,NSApplication *application,BOOL visible) {
    OpenRequestedTab(HasExplicitOpenRequest?RequestedTab:1);
    return YES;
}
__attribute__((constructor)) static void CustomizePreferences(void) {
    InstallLocalPhrases();
    [[NSDistributedNotificationCenter defaultCenter] addObserverForName:[HAOGOU_INPUT_SOURCE stringByAppendingString:@".requestCustomPhraseStatus"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
        if ([note.userInfo[@"target"] isEqual:HAOGOU_SETTINGS_IDENTIFIER]) PublishPhraseStatus(note.userInfo[@"request"]);
    }];
    for (NSString *name in @[@"dev.haogou.openLocalPreferences",@"dev.sgoff.openLocalPreferences",@"dev.haogou.openLocalStatistics",@"dev.sgoff.openLocalStatistics"]) {
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            NSString *target=note.userInfo[@"target"];
            if (target && ![target isEqual:NSBundle.mainBundle.bundleIdentifier]) return;
            NSInteger index=[note.name hasSuffix:@"openLocalStatistics"]?0:[note.userInfo[@"tab"] integerValue];
            HasExplicitOpenRequest=YES;
            if (OpenRequestedTab(index) && note.userInfo[@"request"]) {
                [[NSDistributedNotificationCenter defaultCenter] postNotificationName:@"dev.haogou.preferencesOpened" object:NSBundle.mainBundle.bundleIdentifier userInfo:@{@"request":note.userInfo[@"request"]} deliverImmediately:YES];
            }
        }];
    }
    Class delegate=objc_getClass("SogouPreferenceAppDelegate");
    OriginalLoadPreferencesNib=method_setImplementation(class_getInstanceMethod(delegate,sel_registerName("loadXib:args:")),(IMP)LoadPreferencesNib);
    OriginalBeginSheet=method_setImplementation(class_getInstanceMethod(NSApplication.class,@selector(beginSheet:modalForWindow:modalDelegate:didEndSelector:contextInfo:)),(IMP)BeginSettingsSheet);
    OriginalChangePreferenceSet=method_setImplementation(class_getInstanceMethod(delegate,sel_registerName("changePreferenceSet:")),(IMP)ChangeLocalPreferenceSet);
    class_replaceMethod(delegate,sel_registerName("applicationShouldHandleReopen:hasVisibleWindows:"),(IMP)ReopenPreferences,"B28@0:8@16B24");
    Class config=objc_getClass("SGInputConfig");
    OriginalPrefGetter=method_setImplementation(class_getInstanceMethod(config,sel_registerName("objectForKey:")),(IMP)PreferenceGetter);
    OriginalKeyboardReload=method_setImplementation(class_getInstanceMethod(objc_getClass("SGKeyPressSet"),sel_registerName("reloadPreSet")),(IMP)ReloadKeyboardControls);
    Class cls=objc_getClass("SGPreferenceController");
    Class panelClass=objc_getClass("SGDragPanel");
    Method order=class_getInstanceMethod(panelClass,@selector(orderWindow:relativeTo:));
    if (!order || !class_addMethod(panelClass,@selector(orderWindow:relativeTo:),(IMP)OrderSettingsWindow,method_getTypeEncoding(order))) _exit(75);
    Method animated=class_getInstanceMethod(panelClass,@selector(setFrame:display:animate:));
    Method zoom=class_getInstanceMethod(panelClass,@selector(zoom:));
    Method level=class_getInstanceMethod(panelClass,@selector(setLevel:));
    if (!animated || !zoom || !level) _exit(75);
    OriginalAnimatedFrame=method_getImplementation(animated);
    OriginalZoom=method_getImplementation(zoom);
    OriginalWindowLevel=method_getImplementation(level);
    class_replaceMethod(panelClass,@selector(setFrame:display:animate:),(IMP)SetSettingsFrame,method_getTypeEncoding(animated));
    class_replaceMethod(panelClass,@selector(zoom:),(IMP)ZoomSettingsWindow,method_getTypeEncoding(zoom));
    class_replaceMethod(panelClass,@selector(setLevel:),(IMP)SetSettingsLevel,method_getTypeEncoding(level));
    Method animation=class_getInstanceMethod(cls,sel_registerName("getAnimationRc:"));
    if (!animation || strcmp(method_getTypeEncoding(animation),"{CGRect={CGPoint=dd}{CGSize=dd}}48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16")!=0) _exit(75);
    OriginalAnimationRect=method_setImplementation(animation,(IMP)FixedAnimationRect);
    Method toolbarAction=class_getInstanceMethod(cls,sel_registerName("toolBarSwitch:"));
    if (!toolbarAction || strcmp(method_getTypeEncoding(toolbarAction),"v24@0:8@16")!=0) _exit(75);
    class_replaceMethod(cls,sel_registerName("toolBarSwitch:"),(IMP)SwitchToolbarItem,method_getTypeEncoding(toolbarAction));
    OriginalSwitchTab=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("toolbarWillSwitchToIndex:")),(IMP)SwitchTab);
    OriginalInitPage=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("initLoadPage")),(IMP)InitPage);
    OriginalRefreshTab=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("refreshTab:")),(IMP)RefreshTab);
    Class service=objc_getClass("SGKernelService");
    OriginalRegisterProviders=method_setImplementation(class_getInstanceMethod(service,sel_registerName("registerAllHostProviders")),(IMP)RegisterLocalProviders);
}

// ---- 新设置界面使用的运行时入口（见 preferences_runtime.h） ----
extern "C" {
id HaoGouPrefsController(void) { return ActiveSettingsController; }
NSDictionary *HaoGouPrefsStatisticsSnapshot(void) { return StatisticsSnapshot(); }
void HaoGouPrefsRequestStatistics(void) { RequestStatistics(); }
void HaoGouPrefsOpenGuard(void (^completion)(NSString *)) {
    HaoGouOpenGuardSettings(^(NSError *error){ completion(error?@"无法打开输入源保持设置":nil); });
}
static NSURL *BackupHelperURL(void) {
    NSString *host=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    return [NSURL fileURLWithPath:[host stringByAppendingPathComponent:@"Contents/Helpers/HaoGouBackup.app"]];
}
static BOOL HasOpenEditor(void) {
    NSWindow *native=Object(ActiveSettingsController,"m_panel");
    for (NSWindow *window in NSApp.windows) {
        if (window==native || [window.identifier isEqual:@"HaoGouSettingsUI"]) {
            if (window.attachedSheet) return YES;
        } else if (window.isVisible && window.canBecomeKeyWindow) return YES;
    }
    return NO;
}

static struct stat ProfileBeforeBackup;
static id BackupEventMonitor;
static NSView *BackupShield;
BOOL HaoGouPrefsPauseForBackup(void) {
    NSWindow *window=Object(ActiveSettingsController,"m_panel");
    for (NSWindow *candidate in NSApp.windows)
        if ([candidate.identifier isEqual:@"HaoGouSettingsUI"]) window=candidate;
    NSString *profile=ProfileRoot();
    if (BackupWindow || !window.contentView.superview || HasOpenEditor() || !profile || stat(profile.fileSystemRepresentation,&ProfileBeforeBackup)) return NO;
    NSTextView *editor=(NSTextView *)window.firstResponder;
    if ([editor isKindOfClass:NSTextView.class] && editor.isFieldEditor && ![window makeFirstResponder:nil]) return NO;
    id<HaoGouSettingsBackupWindow> controller=(id)window.windowController;
    if ([controller respondsToSelector:@selector(pauseForBackup)] && ![controller pauseForBackup]) return NO;
    BackupWindow=window;
    window.contentView.alphaValue=0.5;
    NSView *content=window.contentView;
    BackupShield=[[NSView alloc] initWithFrame:content.frame];
    BackupShield.identifier=@"HaoGouBackupShield";
    BackupShield.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
    [content.superview addSubview:BackupShield positioned:NSWindowAbove relativeTo:content];
    [window standardWindowButton:NSWindowCloseButton].enabled=NO;
    NSEventMask input=NSEventMaskKeyDown|NSEventMaskScrollWheel|NSEventMaskLeftMouseDown|NSEventMaskRightMouseDown|NSEventMaskOtherMouseDown;
    BackupEventMonitor=[NSEvent addLocalMonitorForEventsMatchingMask:input handler:^NSEvent *(NSEvent *event){
        return event.window==BackupWindow ? nil : event;
    }];
    return YES;
}

void HaoGouPrefsResumeAfterBackup(void) {
    NSWindow *window=BackupWindow;
    // 恢复以交换目录提交。比较目录身份也能识别交换成功后、发出结果前的崩溃。
    struct stat current;
    NSString *profile=ProfileRoot();
    BOOL restored=!profile || stat(profile.fileSystemRepresentation,&current) ||
        current.st_dev!=ProfileBeforeBackup.st_dev || current.st_ino!=ProfileBeforeBackup.st_ino;
    if (restored) {
        RestoredPhraseFile=YES;
        HaoGouSettingsBackendReloadRestoredProfile();
    }
    id<HaoGouSettingsBackupWindow> controller=(id)window.windowController;
    if ([controller respondsToSelector:@selector(resumeAfterBackup:)]) [controller resumeAfterBackup:restored];
    BackupWindow=nil;
    if (restored && ![window.identifier isEqual:@"HaoGouSettingsUI"]) {
        HaoGouInterfaceSettings *settings=objc_getAssociatedObject(ActiveSettingsController,&InterfaceSettingsKey);
        settings.pinned=[WindowPreferences()[@"pinned"] boolValue];
        [settings.windowChoices selectItemAtIndex:settings.pinned ? 1 : 0];
        ApplyWindowMode(window,settings.pinned);
        [(SGOfflineStatisticsView *)objc_getAssociatedObject(ActiveSettingsController,&StatisticsViewKey) refresh];
    }
    [NSEvent removeMonitor:BackupEventMonitor];
    BackupEventMonitor=nil;
    [BackupShield removeFromSuperview];
    BackupShield=nil;
    window.contentView.alphaValue=1;
    [window standardWindowButton:NSWindowCloseButton].enabled=YES;
}

void HaoGouPrefsOpenBackup(HaoGouBackupAction action, void (^completion)(NSString *)) {
    if (BackupWindow || HasOpenEditor()) { completion(@"请先保存并关闭其他编辑窗口");return; }
    NSURL *helper=BackupHelperURL();
    NSWorkspaceOpenConfiguration *configuration=NSWorkspaceOpenConfiguration.configuration;
    configuration.allowsRunningApplicationSubstitution=NO;
#ifdef HAOGOU_TEST_SANDBOX
    configuration.activates=NO;
#endif
    void (^opened)(NSRunningApplication *,NSError *)=^(NSRunningApplication *app,NSError *error){
        dispatch_async(dispatch_get_main_queue(),^{ completion(error?@"无法打开备份与恢复":nil); });
    };
    if (action==HaoGouBackupActionChoose) {
        [NSWorkspace.sharedWorkspace openApplicationAtURL:helper configuration:configuration completionHandler:opened];
        return;
    }
    NSString *scheme=[NSBundle bundleWithURL:helper].bundleIdentifier;
    NSString *mode=action==HaoGouBackupActionExport?@"export":@"import";
    NSURL *request=scheme?[NSURL URLWithString:[NSString stringWithFormat:@"%@://%@",scheme,mode]]:nil;
    if (!request) { completion(@"无法打开备份与恢复");return; }
    configuration.addsToRecentItems=NO;
    [NSWorkspace.sharedWorkspace openURLs:@[request] withApplicationAtURL:helper configuration:configuration completionHandler:opened];
}
NSDate *HaoGouPrefsLastBackupDate(void) {
    NSString *identifier=[NSBundle bundleWithURL:BackupHelperURL()].bundleIdentifier;
    if (!identifier) return nil;
    CFStringRef domain=(__bridge CFStringRef)identifier;
    CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    id value=CFBridgingRelease(CFPreferencesCopyValue(CFSTR("LastBackupDate"),domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost));
    return [value isKindOfClass:NSDate.class]?value:nil;
}
NSString *HaoGouPrefsProfileRoot(void) { return ProfileRoot(); }
}
