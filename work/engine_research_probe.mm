#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>
#import "input_core_adapter.h"
#import "test_isolation.h"
#import "engine_input_contract_probe.h"
#import "engine_learning_probe.h"
#include <atomic>
#include <copyfile.h>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <fcntl.h>
#include <functional>
#include <unistd.h>

static std::atomic<bool> RefuseWrites{false};
static std::atomic<unsigned> RefusedOpens{0};
static std::atomic<unsigned> RefusedFopens{0};
static std::atomic<unsigned> RefusedWrites{0},RefusedFwrites{0};
static std::atomic<unsigned> RefusedRenames{0};
static std::atomic<unsigned> RefusedUserRenames{0},RefusedUserWrites{0};
static std::atomic<bool> RefuseNativeRename{false},RefuseGuardCopy{false},RefuseGuardCommit{false};
static std::atomic<unsigned> RefusedGuardCopies{0},RefusedGuardCommits{0};
static char SyntheticRoot[4096];
static char RefusedOpenPath[4096],RefusedFopenPath[4096];
static char RefusedWritePath[4096],RefusedFwritePath[4096];
static char RefusedRenamePath[4096];
static bool InSyntheticProfile(const char *path) {
    size_t length=strlen(SyntheticRoot);
    if (!path || !length) return false;
    char resolved[4096];
    if (!realpath(path,resolved)) {
        char parent[4096];
        if (strlcpy(parent,path,sizeof(parent))>=sizeof(parent)) return false;
        char *slash=strrchr(parent,'/');
        if (!slash) return false;
        *slash='\0';
        if (!realpath(parent,resolved)) return false;
        if (strlcat(resolved,"/",sizeof(resolved))>=sizeof(resolved) ||
            strlcat(resolved,slash+1,sizeof(resolved))>=sizeof(resolved)) return false;
    }
    return strncmp(resolved,SyntheticRoot,length)==0 && resolved[length]=='/';
}
static int SyntheticOpen(const char *path,int flags,...) {
    mode_t mode=0;
    if (flags&O_CREAT) {
        va_list arguments; va_start(arguments,flags); mode=va_arg(arguments,int); va_end(arguments);
    }
    if (RefuseWrites.load() && InSyntheticProfile(path) &&
        ((flags&O_ACCMODE)!=O_RDONLY || (flags&(O_CREAT|O_TRUNC)))) {
        if (RefusedOpens.fetch_add(1)==0) strlcpy(RefusedOpenPath,strrchr(path,'/')?strrchr(path,'/')+1:path,sizeof(RefusedOpenPath));
        errno=EACCES;
        return -1;
    }
    return open(path,flags,mode);
}
static FILE *SyntheticFopen(const char *path,const char *mode) {
    if (RefuseWrites.load() && InSyntheticProfile(path) && mode && strpbrk(mode,"wa+")) {
        if (RefusedFopens.fetch_add(1)==0) strlcpy(RefusedFopenPath,strrchr(path,'/')?strrchr(path,'/')+1:path,sizeof(RefusedFopenPath));
        errno=EACCES; return nullptr;
    }
    return fopen(path,mode);
}
static bool SyntheticDescriptor(int descriptor,char *path) {
    return descriptor>=0 && fcntl(descriptor,F_GETPATH,path)==0 && InSyntheticProfile(path);
}
static ssize_t SyntheticWrite(int descriptor,const void *bytes,size_t count) {
    char path[4096];
    if (RefuseWrites.load() && SyntheticDescriptor(descriptor,path)) {
        if (strcmp(strrchr(path,'/')?strrchr(path,'/')+1:path,"sgim_gd_usr.bin")==0) RefusedUserWrites++;
        if (RefusedWrites.fetch_add(1)==0) strlcpy(RefusedWritePath,strrchr(path,'/')?strrchr(path,'/')+1:path,sizeof(RefusedWritePath));
        errno=EACCES; return -1;
    }
    return write(descriptor,bytes,count);
}
static size_t SyntheticFwrite(const void *bytes,size_t size,size_t count,FILE *stream) {
    char path[4096];
    if (RefuseWrites.load() && stream && SyntheticDescriptor(fileno(stream),path)) {
        if (RefusedFwrites.fetch_add(1)==0) strlcpy(RefusedFwritePath,strrchr(path,'/')?strrchr(path,'/')+1:path,sizeof(RefusedFwritePath));
        errno=EACCES; return 0;
    }
    return fwrite(bytes,size,count,stream);
}
static int SyntheticRename(const char *source,const char *destination) {
    if ((RefuseWrites.load() || RefuseNativeRename.load()) && InSyntheticProfile(destination)) {
        if (strcmp(strrchr(destination,'/')?strrchr(destination,'/')+1:destination,"sgim_gd_usr.bin")==0) RefusedUserRenames++;
        if (RefusedRenames.fetch_add(1)==0) strlcpy(RefusedRenamePath,strrchr(destination,'/')?strrchr(destination,'/')+1:destination,sizeof(RefusedRenamePath));
        errno=EACCES; return -1;
    }
    return rename(source,destination);
}
static bool DescriptorInSyntheticProfile(int descriptor,char *path) {
    return descriptor>=0 && fcntl(descriptor,F_GETPATH,path)==0 && InSyntheticProfile(path);
}
static int SyntheticFcopyfile(int source,int destination,copyfile_state_t state,copyfile_flags_t flags) {
    char path[4096];
    if (RefuseGuardCopy.load() && DescriptorInSyntheticProfile(destination,path) &&
        strncmp(strrchr(path,'/')?strrchr(path,'/')+1:path,".haogou-save.",13)==0) {
        RefusedGuardCopies++;
        errno=EACCES; return -1;
    }
    return fcopyfile(source,destination,state,flags);
}
static int SyntheticRenameat(int sourceDirectory,const char *source,int destinationDirectory,const char *destination) {
    char path[4096];
    if (RefuseGuardCommit.load() && DescriptorInSyntheticProfile(destinationDirectory,path) && destination && source &&
        strncmp(destination,"sgim_",5)==0 && strstr(destination,".bin") && strncmp(source,".haogou-save.",13)==0) {
        RefusedGuardCommits++;
        errno=EACCES; return -1;
    }
    return renameat(sourceDirectory,source,destinationDirectory,destination);
}
__attribute__((used)) static struct {const void *replacement; const void *original;} OpenInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)SyntheticOpen,(const void *)open};
__attribute__((used)) static struct {const void *replacement; const void *original;} FopenInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)SyntheticFopen,(const void *)fopen};
__attribute__((used)) static struct {const void *replacement; const void *original;} WriteInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)SyntheticWrite,(const void *)write};
__attribute__((used)) static struct {const void *replacement; const void *original;} FwriteInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)SyntheticFwrite,(const void *)fwrite};
__attribute__((used)) static struct {const void *replacement; const void *original;} RenameInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)SyntheticRename,(const void *)rename};
__attribute__((used)) static struct {const void *replacement; const void *original;} FcopyfileInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)SyntheticFcopyfile,(const void *)fcopyfile};
__attribute__((used)) static struct {const void *replacement; const void *original;} RenameatInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)SyntheticRenameat,(const void *)renameat};

struct Diagnostics { int core, systemDictionary, userDictionary, padding; long parameters; };
static_assert(sizeof(Diagnostics)==24,"Pinned native initialization ABI");
static IMP OriginalInit;
static NSString *ReportPath,*Kind,*Phase,*SyntheticProfile,*GuardScenario;
static NSMutableDictionary *Report;
static BOOL InitReturned,InitSucceeded,Executed;
static bool (*Ready)();
static void *(*Engine)();

static void Require(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:@"EngineResearchFailure" reason:reason userInfo:nil];
}
template<typename T> static T Native(const char *symbol) {
    dlerror();
    void *value=dlsym(RTLD_MAIN_ONLY,symbol);
    const char *error=dlerror();
    Require(value && !error,[NSString stringWithFormat:@"missing native symbol: %s",symbol]);
    Dl_info owner{};
    Require(dladdr(value,&owner) && owner.dli_fname &&
        [[NSString stringWithUTF8String:owner.dli_fname].stringByResolvingSymlinksInPath
         isEqual:NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath],@"native symbol belongs to test executable");
    return reinterpret_cast<T>(value);
}
static NSDictionary *Context(void) {
    TISInputSourceRef source=TISCopyCurrentKeyboardInputSource();
    NSString *value=source?[(__bridge NSString *)TISGetInputSourceProperty(source,kTISPropertyInputSourceID) copy]:@"";
    if (source) CFRelease(source);
    return @{@"source":value ?: @"",@"frontmost_pid":@(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier)};
}
template<typename T> static T Field(void *object,size_t offset) {
    Require(object!=nullptr,@"native object exists before inspecting pinned layout");
    T value{}; memcpy(&value,(char *)object+offset,sizeof(value)); return value;
}
static NSDictionary *Models(void) {
    void *parameters=Native<void*(*)()>("_ZN19_sgime_core_pinyin_12t_parameters11GetInstanceEv")();
    void *manager=Native<void*(*)()>("_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager11GetInstanceEv")();
    auto storage=Native<void*(*)(void*,int)>("_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager18GetDictStorageBaseE12e_dictTypeID");
    auto sortAttached=Native<bool(*)(void*)>("_ZNK19_sgime_core_pinyin_18t_sortFeatureModel8IsAttachEv");
    auto languageAttached=Native<bool(*)(void*)>("_ZNK19_sgime_core_pinyin_18LocalLanguageModel8IsAttachEv");
    NSMutableArray *models=[NSMutableArray array];
    for (int type : {0x71,0x72,0x73}) {
        void *object=storage(manager,type);
        NSMutableDictionary *row=[@{@"type":@(type),@"present":@(object!=nullptr)} mutableCopy];
        if (object) row[@"attached"]=@(type==0x73?languageAttached(object):sortAttached(object));
        if (type==0x71) {
            void *item=Field<void*>(manager,0xa0+type*8);
            row[@"registered_storage_matches_export"]=@(item && Field<void*>(item,0x58)==object);
        }
        [models addObject:row];
    }
    void *input=Field<void*>(Engine(),0);
    void *pinyin=Field<void*>(input,0xc);
    using Callback=std::function<bool(std::function<bool()>)>;
    static_assert(sizeof(Callback)==32,"Pinned callback ABI");
    Callback callback=Native<Callback(*)(void*)>("_ZN19_sgime_core_pinyin_12t_parameters26GetGenModelProcessCallBackEv")(parameters);
    return @{
        @"degraded":@(Native<bool(*)(void*)>("_ZNK19_sgime_core_pinyin_12t_parameters19IsGenerativeDegradeEv")(parameters)),
        @"device_grade":@(Native<int(*)(void*)>("_ZN19_sgime_core_pinyin_12t_parameters14GetDeviceGradeEv")(parameters)),
        @"ltr_allowed":@(Native<bool(*)(void*)>("_ZNK19_sgime_core_pinyin_12t_parameters26IsDeviceGradeAllowLtrModelEv")(parameters)),
        @"async_model_load":@(Native<bool(*)(void*)>("_ZN19_sgime_core_pinyin_12t_parameters25GetGenerateModelAsyncLoadEv")(parameters)),
        @"model_callback_present":@(bool(callback)),
        @"models":models,@"feature_sort_mode":@(Field<int>(pinyin,0x320)),
        @"feature_sort_handler_present":@(Field<void*>(pinyin,0x318)!=nullptr)};
}
static NSDictionary *PrimaryDictionaryState(void) {
    NSString *path=[SyntheticProfile stringByAppendingPathComponent:@"sgim_gd_usr.bin"];
    Require([path.stringByResolvingSymlinksInPath isEqual:path],@"synthetic primary dictionary must not redirect");
    NSError *error=nil;
    NSData *data=[NSData dataWithContentsOfFile:path options:0 error:&error];
    if (!data) return @{@"exists":@NO,@"read_error":@(error.code)};
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    NSMutableString *hex=[NSMutableString string];
    for (unsigned char byte:digest) [hex appendFormat:@"%02x",byte];
    return @{@"exists":@YES,@"bytes":@(data.length),@"sha256":hex};
}
static void WriteReport(void) {
    NSError *error=nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:Report options:NSJSONWritingPrettyPrinted error:&error];
    if (!data || ![data writeToFile:ReportPath options:NSDataWritingAtomic error:&error]) _exit(74);
}
static unsigned GuardHitCount(void) {
    auto count=reinterpret_cast<unsigned(*)()>(dlsym(RTLD_DEFAULT,"HaoGouSaveGuardTestTakeHitCount"));
    Require(count!=nullptr,@"test save guard hit counter is unavailable");
    return count();
}
static void ResetGuardFaults(void) {
    RefuseNativeRename=false; RefuseGuardCopy=false; RefuseGuardCommit=false;
}
static void ArmGuardFault(void) {
    RefusedUserRenames=0; RefusedGuardCopies=0; RefusedGuardCommits=0;
    RefuseNativeRename=true;
    if ([GuardScenario containsString:@"copy_failure"]) RefuseGuardCopy=true;
    if ([GuardScenario containsString:@"commit_failure"]) RefuseGuardCommit=true;
}
static void RequirePersistenceFailure(NSDictionary *result) {
    Require(![result[@"passed"] boolValue] && [result[@"step"] isEqual:@"save"] &&
        [result[@"error_domain"] isEqual:HaoGouCoreErrorDomain] && [result[@"error_code"] integerValue]==HaoGouCorePersistenceFailed,
        @"guarded save did not report the protected persistence failure");
}
static void Exercise(void) {
    @autoreleasepool {
        if (Executed) return;
        Executed=YES;
        @try {
            Require(NSThread.isMainThread && InitReturned && InitSucceeded && Ready() && Engine(),@"native initialization completed on main thread");
            NSError *error=nil;
            HaoGouInputCore *core=[HaoGouInputCore attachWithError:&error];
            Require(core && !error,@"core attached to isolated engine");
            Report[@"models_before"]=Models();
            if ([Kind isEqual:@"input"]) {
                NSMutableArray *samples=[NSMutableArray array];
                for (NSString *input in @[@"nihao",@"zhongguo",@"beijing",@"jintiantianqihenhao",@"xi'an",@"abc123"]) {
                    Require([core resetWithError:&error] && [core appendInput:input error:&error],@"model comparison input accepted");
                    NSArray *candidates=[core candidatesWithError:&error];
                    Require(candidates && !error,@"model comparison candidates available");
                    [samples addObject:@{@"input":input,@"candidates":candidates}];
                }
                Report[@"model_input_samples"]=samples;
                NSDictionary *result=HaoGouProbeInputContract(core);
                Report[@"input_contract"]=result;
                Require([result[@"passed"] boolValue],result[@"failure"] ?: @"input contract failed");
            } else if ([Kind isEqual:@"learning"]) {
                if (GuardScenario.length) {
                    BOOL existing=[GuardScenario hasPrefix:@"existing_"] || [GuardScenario hasPrefix:@"retry_existing_"];
                    Report[@"primary_dictionary_before_learning"]=PrimaryDictionaryState();
                    NSDictionary *training=HaoGouProbeLearning(core,@"train_without_save");
                    Report[@"learning"]=training;
                    Require([training[@"passed"] boolValue],@"guard training phase failed");
                    ArmGuardFault();
                    NSDictionary *save=HaoGouProbeLearning(core,@"save_only");
                    Report[@"guard_save"]=save;
                    Report[@"guard_hits_after_save"]=@(GuardHitCount());
                    Report[@"refused_primary_dictionary_renames"]=@(RefusedUserRenames.load());
                    Report[@"refused_guard_copy_operations"]=@(RefusedGuardCopies.load());
                    Report[@"refused_guard_commit_operations"]=@(RefusedGuardCommits.load());
                    Report[@"primary_dictionary_after_guard_save"]=PrimaryDictionaryState();
                    if ([GuardScenario isEqual:@"fallback_success"]) {
                        Require([save[@"passed"] boolValue] && [Report[@"guard_hits_after_save"] unsignedIntValue]>0 &&
                            RefusedUserRenames.load()>0 && [Report[@"primary_dictionary_after_guard_save"][@"exists"] boolValue],
                            @"guarded fallback did not replace the new synthetic dictionary");
                    } else {
                        RequirePersistenceFailure(save);
                        Require([Report[@"guard_hits_after_save"] unsignedIntValue]>0 && RefusedUserRenames.load()>0,
                            @"native replacement failure did not reach the guarded fallback");
                        if ([GuardScenario containsString:@"copy_failure"]) Require(RefusedGuardCopies.load()>0,@"guard copy fault did not execute");
                        if ([GuardScenario containsString:@"commit_failure"]) Require(RefusedGuardCommits.load()>0,@"guard commit fault did not execute");
                        if (existing) Require([Report[@"primary_dictionary_before_learning"] isEqual:Report[@"primary_dictionary_after_guard_save"]],
                            @"existing synthetic dictionary changed after protected save failure");
                        else Require(![Report[@"primary_dictionary_after_guard_save"][@"exists"] boolValue],
                            @"failed first save created a synthetic dictionary");
                    }
                    if ([GuardScenario hasPrefix:@"retry_"]) {
                        ResetGuardFaults();
                        NSDictionary *retry=HaoGouProbeLearning(core,@"save_only");
                        Report[@"guard_retry_save"]=retry;
                        Report[@"primary_dictionary_after_retry"]=PrimaryDictionaryState();
                        Require([retry[@"passed"] boolValue] && [Report[@"primary_dictionary_after_retry"][@"exists"] boolValue],
                            @"same-process retry did not persist after protected failure");
                    }
                    ResetGuardFaults();
                } else {
                BOOL fault=[Phase isEqual:@"fail_save"] || [Phase isEqual:@"fail_retry"];
                Report[@"primary_dictionary_before_learning"]=PrimaryDictionaryState();
                if (fault) { RefusedOpens=0; RefusedFopens=0; RefusedWrites=0; RefusedFwrites=0; RefusedRenames=0; RefusedUserRenames=0; RefusedUserWrites=0; RefuseWrites=true; }
                NSDictionary *result=HaoGouProbeLearning(core,fault?@"train_without_save":Phase);
                Report[@"learning"]=result;
                Require([result[@"passed"] boolValue],@"learning phase failed");
                if (fault) {
                    NSDictionary *failureSave=HaoGouProbeLearning(core,@"save_only");
                    Report[@"failure_save"]=failureSave;
                    Report[@"refused_native_write_opens"]=@(RefusedOpens.load());
                    Report[@"refused_native_write_fopens"]=@(RefusedFopens.load());
                    Report[@"first_refused_open_filename"]=[NSString stringWithUTF8String:RefusedOpenPath];
                    Report[@"first_refused_fopen_filename"]=[NSString stringWithUTF8String:RefusedFopenPath];
                    Report[@"refused_native_writes"]=@(RefusedWrites.load());
                    Report[@"refused_native_fwrites"]=@(RefusedFwrites.load());
                    Report[@"first_refused_write_filename"]=[NSString stringWithUTF8String:RefusedWritePath];
                    Report[@"first_refused_fwrite_filename"]=[NSString stringWithUTF8String:RefusedFwritePath];
                    Report[@"refused_native_renames"]=@(RefusedRenames.load());
                    Report[@"first_refused_rename_filename"]=[NSString stringWithUTF8String:RefusedRenamePath];
                    Report[@"refused_primary_dictionary_renames"]=@(RefusedUserRenames.load());
                    Report[@"refused_primary_dictionary_fallback_writes"]=@(RefusedUserWrites.load());
                    Require(RefusedUserRenames.load()>0 && RefusedUserWrites.load()>0,@"primary user dictionary replacement and copy fallback both reached the injected failure");
                    Require([failureSave[@"passed"] boolValue],@"save wrapper returned after native write-open failure");
                    Report[@"primary_dictionary_after_failure"]=PrimaryDictionaryState();
                    if ([Phase isEqual:@"fail_retry"]) {
                        RefuseWrites=false;
                        NSDictionary *retry=HaoGouProbeLearning(core,@"save_only");
                        Report[@"retry_save"]=retry;
                        Require([retry[@"passed"] boolValue],@"save invocation retried after fault removed");
                        Report[@"primary_dictionary_after_retry"]=PrimaryDictionaryState();
                    }
                }
                }
            } else {
                Require(NO,@"unknown experiment kind");
            }
            Report[@"models_after"]=Models();
            Report[@"passed"]=@YES;
        } @catch(NSException *exception) {
            RefuseWrites=false;
            Report[@"passed"]=@NO;
            Report[@"failure"]=exception.reason ?: exception.name;
        }
        Report[@"context_after"]=Context();
        NSDictionary *finalIsolation=[HaoGouTestIsolation status];
        Report[@"isolation_after"]=finalIsolation;
        if (![finalIsolation[@"native_temp_redirect_ready"] boolValue] || ![finalIsolation[@"shared_native_temp_read_denied"] boolValue]) {
            Report[@"passed"]=@NO;
            Report[@"failure"]=@"native temporary file isolation is unavailable";
        }
        BOOL immediate=[Kind isEqual:@"learning"];
        Report[@"exit_strategy"]=immediate?@"_exit_no_destructors_no_termination_notification":@"NSApplication_terminate";
        WriteReport();
        if (immediate) _exit([Report[@"passed"] boolValue]?0:1);
        [NSApplication.sharedApplication terminate:nil];
    }
}
static BOOL ObserveInit(id self,SEL selector,id version,id compiled,id os,id system,id user,Diagnostics *diagnostics) {
    BOOL result=((BOOL(*)(id,SEL,id,id,id,id,id,Diagnostics*))OriginalInit)(self,selector,version,compiled,os,system,user,diagnostics);
    InitReturned=YES; InitSucceeded=result;
    Report[@"initialization_returned_success"]=@(result);
    return result;
}
__attribute__((constructor)) static void BeginResearch(void) {
    @autoreleasepool {
        NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
        if (!identifier.length || [identifier rangeOfString:@"^dev\\.ht[0-9]{3}t\\.inputmethod$" options:NSRegularExpressionSearch].location==NSNotFound) _exit(65);
        const char *report=getenv("HAOGOU_RESEARCH_REPORT"),*kind=getenv("HAOGOU_RESEARCH_KIND"),*phase=getenv("HAOGOU_RESEARCH_PHASE"),*guard=getenv("HAOGOU_RESEARCH_GUARD_SCENARIO");
        if (!report || !kind || !phase) _exit(65);
        ReportPath=[NSString stringWithUTF8String:report]; Kind=[NSString stringWithUTF8String:kind]; Phase=[NSString stringWithUTF8String:phase];
        if (guard) GuardScenario=[NSString stringWithUTF8String:guard];
        NSString *root=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent;
        if (![ReportPath.stringByDeletingLastPathComponent isEqual:root]) _exit(65);
        Report=[@{@"kind":Kind,@"phase":Phase,@"guard_scenario":GuardScenario ?: @"",@"pid":@(getpid()),@"context_before":Context(),
            @"system_keyboard_events":@NO,@"source_registration_requested":@NO} mutableCopy];
        @try {
            NSDictionary *descriptor=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"session.json"]] options:0 error:nil];
            NSString *profile=descriptor[@"profile"];
            SyntheticProfile=[profile copy];
            NSString *expected=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Application Support/%@/InputMethod/%@PY",descriptor[@"namespace"],descriptor[@"namespace"]]];
            Require([profile isEqual:expected] && [profile.stringByResolvingSymlinksInPath isEqual:profile],@"write fault root is canonical synthetic profile");
            NSString *dataRoot=profile.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
            Require([dataRoot.stringByResolvingSymlinksInPath isEqual:dataRoot],@"synthetic data root is canonical");
            Require(strlcpy(SyntheticRoot,dataRoot.fileSystemRepresentation,sizeof(SyntheticRoot))<sizeof(SyntheticRoot),@"synthetic data root fits fault guard");
            Report[@"write_fault_scope"]=@"this session synthetic data root, including its input profile and local caches";
            NSDictionary *isolation=[HaoGouTestIsolation status];
            Require([isolation[@"sandbox_ready"] boolValue] && [isolation[@"production_reads_denied"] boolValue] && [isolation[@"production_writes_denied"] boolValue] &&
                [isolation[@"native_temp_redirect_ready"] boolValue] && [isolation[@"shared_native_temp_read_denied"] boolValue],@"production and shared temporary storage isolation enforced");
            Report[@"isolation"]=isolation;
            Ready=Native<bool(*)()>("_Z16gateway_is_readyv"); Engine=Native<void*(*)()>("_Z18gateway_get_enginev");
            Method method=class_getClassMethod(objc_getClass("SGEngineLifecycle"),sel_registerName("initWithImeVersion:compileTime:osVersion:sysPath:usrPath:initDiagnostics:"));
            Require(method && strcmp(method_getTypeEncoding(method),"B64@0:8@16@24@32@40@48^{?=iiiq}56")==0,@"native initialization ABI verified");
            OriginalInit=method_setImplementation(method,(IMP)ObserveInit);
            [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *note){
                dispatch_async(dispatch_get_main_queue(),^{Exercise();});
            }];
        } @catch(NSException *exception) {
            Report[@"passed"]=@NO; Report[@"failure"]=exception.reason ?: exception.name;
            WriteReport(); _exit(1);
        }
    }
}
