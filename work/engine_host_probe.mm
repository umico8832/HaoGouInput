#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "input_core_adapter.h"
#import "test_isolation.h"
#include <dlfcn.h>
#include <unistd.h>

struct InitDiagnostics { int core, systemDictionary, userDictionary, padding; long parameters; };
static_assert(sizeof(InitDiagnostics)==24, "Pinned native diagnostics ABI");
using InitFunction=BOOL(*)(id,SEL,id,id,id,id,id,InitDiagnostics *);
using ServerFunction=void *(*)(void *,SEL,void *,void *);
static IMP OriginalInit, OriginalServer, OriginalServerAlloc, OriginalRun;
static bool (*IsReady)();
static void *(*GetEngine)();
static void *(*GetParameters)();
static bool (*IsDegraded)(void *);
static NSMutableDictionary *Report;
static NSString *ReportPath, *Group, *Phase, *EmptyResources;
static unsigned Sequence, InitReturned, ServerCalled, RunCalled, InitCalls, ServersCreated;
static BOOL InitializationSucceeded, BlockServer, Negative, Finished;

static void Require(BOOL value, NSString *reason) {
    if (!value) @throw [NSException exceptionWithName:@"EngineHostExperiment" reason:reason userInfo:nil];
}
static void WriteReport(void) {
    NSError *error=nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:Report options:NSJSONWritingPrettyPrinted error:&error];
    if (!data || ![data writeToFile:ReportPath options:NSDataWritingAtomic error:&error]) _exit(74);
}
static NSString *CurrentSource(void) {
    TISInputSourceRef source=TISCopyCurrentKeyboardInputSource();
    NSString *value=source?[(__bridge NSString *)TISGetInputSourceProperty(source,kTISPropertyInputSourceID) copy]:@"";
    if (source) CFRelease(source);
    return value ?: @"";
}
static NSDictionary *Context(void) {
    return @{@"source":CurrentSource(),@"frontmost_pid":@(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier)};
}
static void *Symbol(const char *name) {
    dlerror();
    void *pointer=dlsym(RTLD_MAIN_ONLY,name);
    const char *failure=dlerror();
    Require(pointer && !failure,[NSString stringWithFormat:@"symbol lookup failed: %s",name]);
    Dl_info image{};
    Require(dladdr(pointer,&image) && image.dli_fname &&
        [[NSString stringWithUTF8String:image.dli_fname].stringByResolvingSymlinksInPath
         isEqual:NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath],@"symbol must belong to isolated executable");
    return pointer;
}
static void ValidateMethod(Method method, unsigned arguments, const char *returnType) {
    Require(method!=nullptr,@"required native method was not found");
    Require(method_getNumberOfArguments(method)==arguments,
        [NSString stringWithFormat:@"native method %s has %u arguments; expected %u (%s)",
         sel_getName(method_getName(method)),method_getNumberOfArguments(method),arguments,method_getTypeEncoding(method)]);
    char *type=method_copyReturnType(method);
    BOOL matches=type && strcmp(type,returnType)==0;
    free(type);
    Require(matches,@"native method return type matches baseline");
}
static NSArray *Candidates(HaoGouInputCore *core,NSString *input) {
    NSError *error=nil;
    Require([core resetWithError:&error] && !error,@"reset succeeds");
    Require([core appendInput:input error:&error] && !error,@"synthetic input accepted");
    NSArray *values=[core candidatesWithError:&error];
    Require(values && !error,@"candidate snapshot available");
    return values;
}
static NSArray *InputCases(HaoGouInputCore *core) {
    NSMutableArray *cases=[NSMutableArray array];
    for (NSString *input in @[@"nihao",@"zhongguo",@"beijingtiananmen",@"jintiantianqihenhao",@"woaizhongguo",
        @"zhongwenshurufa",@"xi'an",@"chang'an",@"chongqing",@"yingwen",@"nihaoshijie",@"shuangpin",@"nh",@"zgrm",@"abc123",@"123",@"hello"]) {
        NSArray *values=Candidates(core,input);
        Report[@"current_input"]=input;
        Report[@"current_candidate_count"]=@(values.count);
        NSError *error=nil;
        NSString *committed=[core selectCandidateAtIndex:0 error:&error];
        if (values.count) {
            Require(committed && !error && [committed isEqual:values[0]],@"returned commit matches first candidate");
        } else {
            Require((committed && !error && [committed isEqual:input]) ||
                (!committed && error.code==HaoGouCoreInputRejected),@"literal-input outcome follows native acceptance or rejection");
        }
        [cases addObject:@{@"input":input,@"candidates":values,@"selection_accepted":@(committed!=nil),
            @"selection_error":@(error.code),@"committed_text":committed ?: @""}];
    }
    return cases;
}
static void Exercise(void) {
    @autoreleasepool {
        if (Finished) return;
        Finished=YES;
        NSString *stage=@"initialization completion";
        @try {
            Require(NSThread.isMainThread,@"all engine operations stay on main thread");
            Require(InitCalls==1 && InitReturned && InitializationSucceeded,@"original initialization returned success exactly once");
            Require(IsReady() && GetEngine(),@"gateway remains available after initialization returned");
            Require(InitReturned<ServerCalled && ServerCalled<RunCalled,@"initialization returned before server attempt and application run");
            Require(BlockServer?ServersCreated==0:ServersCreated==1,@"IMK server outcome matches experimental group");
            Report[@"initial_degraded_flag"]=@(IsDegraded(GetParameters()));
            stage=@"core attach";
            NSError *error=nil;
            HaoGouInputCore *core=[HaoGouInputCore attachWithError:&error];
            Require(core && !error,@"core adapter attaches");
            stage=@"input and selection";
            Report[@"input_cases"]=InputCases(core);
            NSArray *before=Candidates(core,@"nihao");
            NSUInteger prior=[before indexOfObject:@"倪浩"];
            Require(prior!=NSNotFound,@"synthetic learning target exists");
            Report[@"target_rank_before"]=@(prior);
            Report[@"learning_target"]=@"倪浩";
            if ([Phase isEqual:@"training"]) {
                stage=@"learning";
                Require(prior>0,@"target is not already first before training");
                for (unsigned i=0;i<30;i++) {
                    NSArray *values=Candidates(core,@"nihao");
                    NSUInteger index=[values indexOfObject:@"倪浩"];
                    Require(index!=NSNotFound,@"learning target remains available");
                    Require([[core selectCandidateAtIndex:index error:&error] isEqual:@"倪浩"] && !error,@"synthetic target selected");
                    Require([core learnSelectionWithError:&error] && !error,@"selection explicitly learned");
                }
                stage=@"save invocation";
                Require([core saveLearningWithError:&error] && !error,@"native save invocation completed");
                Report[@"save_invocation_completed"]=@YES;
                Report[@"training_iterations"]=@30;
                NSArray *after=Candidates(core,@"nihao");
                Require([after.firstObject isEqual:@"倪浩"],@"target promoted to first");
                Report[@"target_rank_after"]=@0;
            } else if ([Phase isEqual:@"restart"]) {
                stage=@"restart persistence";
                Require(prior==0,@"learned first rank survives a normal process restart");
                Report[@"learning_survived_restart"]=@YES;
            } else {
                Require([Phase isEqual:@"fresh"] && prior>0,@"fresh profile restores untrained rank");
                Report[@"fresh_profile_untrained"]=@YES;
            }
            Require([core resetWithError:&error] && !error,@"final composition reset");
            Report[@"passed"]=@YES;
        } @catch (NSException *exception) {
            Report[@"passed"]=@NO;
            Report[@"failed_stage"]=stage;
            Report[@"failure"]=exception.reason ?: exception.name;
        }
        Report[@"context_after"]=Context();
        Report[@"isolation_after"]=[HaoGouTestIsolation status];
        Report[@"server_attempt_order"]=@(ServerCalled);
        Report[@"server_objects_returned"]=@(ServersCreated);
        Report[@"application_run_order"]=@(RunCalled);
        Report[@"requested_normal_termination"]=@YES;
        WriteReport();
        [NSApplication.sharedApplication terminate:nil];
    }
}
static BOOL ObserveInit(id self,SEL selector,id version,id compiled,id os,id system,id user,InitDiagnostics *diagnostics) {
    InitCalls++;
    unsigned begin=++Sequence;
    Report[@"init_enter_order"]=@(begin);
    NSString *resources=Negative?EmptyResources:system;
    if (Negative) {
        BOOL directory=NO;
        Require([NSFileManager.defaultManager fileExistsAtPath:resources isDirectory:&directory] && directory,@"negative resource directory exists");
        Require([NSFileManager.defaultManager contentsOfDirectoryAtPath:resources error:nil].count==0,@"negative resource directory is empty");
        Report[@"empty_resource_fault_applied"]=@YES;
    }
    BOOL result=((InitFunction)OriginalInit)(self,selector,version,compiled,os,resources,user,diagnostics);
    InitReturned=++Sequence;
    InitializationSucceeded=result;
    Report[@"init_return_order"]=@(InitReturned);
    Report[@"init_returned_success"]=@(result);
    Report[@"gateway_ready_after_init"]=@(IsReady());
    Report[@"engine_present_after_init"]=@(GetEngine()!=nullptr);
    if (diagnostics) Report[@"diagnostics"]=@{@"core":@(diagnostics->core),@"system_dictionary":@(diagnostics->systemDictionary),
        @"user_dictionary":@(diagnostics->userDictionary),@"parameters":@(diagnostics->parameters)};
    if (Negative) {
        BOOL rejected=!result && !IsReady() && !GetEngine();
        Report[@"passed"]=@(rejected);
        Report[@"negative_failure_observed"]=@(rejected);
        if (!rejected) Report[@"failure"]=@"empty-resource fault did not produce the expected initialization failure";
        Report[@"context_after"]=Context();
        Report[@"isolation_after"]=[HaoGouTestIsolation status];
        Report[@"normal_exit_after_negative_result"]=@YES;
        WriteReport();
        exit(rejected?0:1);
    }
    return result;
}
static void *ObserveServer(void *self,SEL selector,void *name,void *bundle) {
    ServerCalled=++Sequence;
    if (BlockServer) {
        id unused=(__bridge_transfer id)self;
        (void)unused;
        return nullptr;
    }
    void *server=((ServerFunction)OriginalServer)(self,selector,name,bundle);
    ServersCreated+=server!=nullptr;
    return server;
}
static void *ObserveServerAlloc(void *self,SEL selector) {
    void *instance=((void *(*)(void *,SEL))OriginalServerAlloc)(self,selector);
    @try {
        Require(instance!=nullptr,@"IMKServer allocation returned an instance");
        Class concrete=object_getClass((__bridge id)instance);
        Report[@"imk_concrete_class"]=NSStringFromClass(concrete);
        SEL initialize=sel_registerName("initWithName:bundleIdentifier:");
        Method method=class_getInstanceMethod(concrete,initialize);
        ValidateMethod(method,4,"@");
        Require(!OriginalServer,@"exactly one server allocation observed");
        OriginalServer=method_getImplementation(method);
        class_replaceMethod(concrete,initialize,(IMP)ObserveServer,method_getTypeEncoding(method));
    } @catch(NSException *exception) {
        Report[@"passed"]=@NO; Report[@"failed_stage"]=@"concrete IMKServer interception";
        Report[@"failure"]=exception.reason ?: exception.name; WriteReport(); exit(1);
    }
    return instance;
}
static void ObserveRun(id self,SEL selector) {
    RunCalled=++Sequence;
    ((void(*)(id,SEL))OriginalRun)(self,selector);
}
__attribute__((constructor)) static void BeginEngineHostExperiment(void) {
    @autoreleasepool {
        NSString *identity=NSBundle.mainBundle.bundleIdentifier;
        if ([identity rangeOfString:@"^dev\\.ht[0-9]{3}t\\.inputmethod$" options:NSRegularExpressionSearch].location==NSNotFound) _exit(65);
        const char *report=getenv("HAOGOU_E2_REPORT"),*group=getenv("HAOGOU_E2_GROUP"),*phase=getenv("HAOGOU_E2_PHASE");
        if (!report || !group || !phase) _exit(65);
        ReportPath=[NSString stringWithUTF8String:report]; Group=[NSString stringWithUTF8String:group]; Phase=[NSString stringWithUTF8String:phase];
        NSString *root=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent;
        if (![ReportPath.stringByDeletingLastPathComponent isEqual:root]) _exit(65);
        Report=[NSMutableDictionary dictionaryWithDictionary:@{@"group":Group,@"phase":Phase,@"pid":@(getpid()),
            @"context_before":Context(),@"system_keyboard_events":@NO,@"input_source_registration_requested":@NO,
            @"scope":@"isolated original executable with existing frameworks and application run loop"}];
        @try {
            NSDictionary *isolation=[HaoGouTestIsolation status];
            Require([isolation[@"sandbox_ready"] boolValue] && [isolation[@"production_reads_denied"] boolValue] &&
                [isolation[@"production_writes_denied"] boolValue] && [isolation[@"native_temp_redirect_ready"] boolValue] &&
                [isolation[@"shared_native_temp_read_denied"] boolValue],@"test sandbox protects production and shared temporary storage before native initialization");
            Report[@"isolation"]=isolation;
            Require([@[@"A",@"B",@"D"] containsObject:Group],@"recognized experiment group");
            Negative=[Group isEqual:@"D"]; BlockServer=![Group isEqual:@"A"];
            EmptyResources=[root stringByAppendingPathComponent:@"empty-resources"];
            IsReady=reinterpret_cast<bool(*)()>(Symbol("_Z16gateway_is_readyv"));
            GetEngine=reinterpret_cast<void*(*)()>(Symbol("_Z18gateway_get_enginev"));
            GetParameters=reinterpret_cast<void*(*)()>(Symbol("_ZN19_sgime_core_pinyin_12t_parameters11GetInstanceEv"));
            IsDegraded=reinterpret_cast<bool(*)(void*)>(Symbol("_ZNK19_sgime_core_pinyin_12t_parameters19IsGenerativeDegradeEv"));
            Method init=class_getClassMethod(objc_getClass("SGEngineLifecycle"),sel_registerName("initWithImeVersion:compileTime:osVersion:sysPath:usrPath:initDiagnostics:"));
            Report[@"method_being_checked"]=@"SGEngineLifecycle initialization";
            ValidateMethod(init,8,"B");
            Class serverClass=(__bridge Class)dlsym(RTLD_DEFAULT,"OBJC_CLASS_$_IMKServer");
            Report[@"imk_runtime_class"]=serverClass?NSStringFromClass(serverClass):@"unresolved";
            Method allocation=class_getClassMethod(serverClass,@selector(alloc));
            Report[@"method_being_checked"]=@"IMKServer allocation";
            ValidateMethod(allocation,2,"@");
            Method run=class_getInstanceMethod(NSApplication.class,@selector(run));
            Report[@"method_being_checked"]=@"NSApplication run";
            ValidateMethod(run,2,"v");
            OriginalInit=method_setImplementation(init,(IMP)ObserveInit);
            OriginalServerAlloc=method_getImplementation(allocation);
            class_replaceMethod(object_getClass(serverClass),@selector(alloc),(IMP)ObserveServerAlloc,method_getTypeEncoding(allocation));
            OriginalRun=method_setImplementation(run,(IMP)ObserveRun);
            [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *note){
                Report[@"application_finished_launching"]=@YES;
                dispatch_async(dispatch_get_main_queue(),^{Exercise();});
            }];
            Report[@"probe_installed"]=@YES;
        } @catch(NSException *exception) {
            Report[@"passed"]=@NO; Report[@"failed_stage"]=@"probe setup"; Report[@"failure"]=exception.reason ?: exception.name;
            WriteReport(); exit(1);
        }
    }
}
