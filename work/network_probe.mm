#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "offline_network.h"
#include <dlfcn.h>
#include <initializer_list>
#include <execinfo.h>
#include <sys/socket.h>
#include <fcntl.h>
#include <unistd.h>
#include <cerrno>

static unsigned long TaskFactoryCalls;
static unsigned long InetCalls;
static NSUInteger InstrumentedFactories;
static NSMutableArray *TaskStacks;

static void RecordFactory(SEL selector) {
    __atomic_add_fetch(&TaskFactoryCalls,1,__ATOMIC_RELAXED);
    void *frames[18];
    int count=backtrace(frames,18);
    NSMutableArray *callers=[NSMutableArray array];
    for (int i=1;i<count;i++) {
        Dl_info info;
        if (!dladdr(frames[i],&info) || !info.dli_sname) continue;
        NSString *symbol=[NSString stringWithUTF8String:info.dli_sname];
        [callers addObject:symbol.length>300?[symbol substringToIndex:300]:symbol];
    }
    @synchronized([NSProcessInfo class]) {
        if (!TaskStacks) TaskStacks=[NSMutableArray array];
        if (TaskStacks.count<8) [TaskStacks addObject:@{@"selector":NSStringFromSelector(selector),@"callers":callers}];
    }
}

static id RecordTask(id object,SEL selector,id request,id completion) {
    RecordFactory(selector);
    return nil;
}
static id RecordTaskWithoutCompletion(id object,SEL selector,id request) {
    RecordFactory(selector);
    return nil;
}
static id RecordTask3(id object,SEL selector,id request,id argument,id completion) {
    RecordFactory(selector);
    return nil;
}
static id RecordTask4(id object,SEL selector,id request,id first,id second,id completion) {
    RecordFactory(selector);
    return nil;
}
static int RecordConnect(int socket,const struct sockaddr *address,socklen_t length) {
    if (address && (address->sa_family==AF_INET || address->sa_family==AF_INET6))
        __atomic_add_fetch(&InetCalls,1,__ATOMIC_RELAXED);
    return connect(socket,address,length);
}
__attribute__((used)) static struct { const void *replacement; const void *original; } ConnectInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)RecordConnect,(const void *)connect};

static id Object(id receiver,const char *selector) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector));
}
static void HideWindow(id window,SEL selector,id sender) { [window orderOut:nil]; }
static void HideKeyWindow(id window,SEL selector) { [window orderOut:nil]; }
static void KeepFocus(id app,SEL selector,BOOL active) {}

static void InstallFactoryCounters(void) {
    unsigned count=0;
    Class *classes=objc_copyClassList(&count);
    Class session=[NSURLSession class];
    Class afSession=objc_getClass("AFURLSessionManager");
    for (unsigned i=0;i<count;i++) {
        BOOL relevant=NO;
        for (Class type=classes[i];type;type=class_getSuperclass(type)) if (type==session || (afSession && type==afSession)) {relevant=YES;break;}
        if (!relevant) continue;
        unsigned methodCount=0;
        Method *methods=class_copyMethodList(classes[i],&methodCount);
        for (unsigned j=0;j<methodCount;j++) {
            NSString *name=NSStringFromSelector(method_getName(methods[j]));
            BOOL completion=[@[@"dataTaskWithRequest:completionHandler:",@"dataTaskWithURL:completionHandler:",
                @"downloadTaskWithRequest:completionHandler:",@"downloadTaskWithURL:completionHandler:",
                @"downloadTaskWithResumeData:completionHandler:"] containsObject:name];
            BOOL noCompletion=[@[@"dataTaskWithRequest:",@"dataTaskWithURL:",@"downloadTaskWithRequest:",@"downloadTaskWithURL:"] containsObject:name];
            BOOL three=[@[@"uploadTaskWithRequest:fromData:completionHandler:",@"uploadTaskWithRequest:fromFile:completionHandler:",@"uploadTaskWithStreamedRequest:progress:completionHandler:"] containsObject:name];
            BOOL four=[@[@"dataTaskWithRequest:uploadProgress:downloadProgress:completionHandler:",
                @"downloadTaskWithRequest:progress:destination:completionHandler:",@"downloadTaskWithResumeData:progress:destination:completionHandler:",
                @"uploadTaskWithRequest:fromData:progress:completionHandler:",@"uploadTaskWithRequest:fromFile:progress:completionHandler:"] containsObject:name];
            if (!completion && !noCompletion && !three && !four) continue;
            method_setImplementation(methods[j],four?(IMP)RecordTask4:three?(IMP)RecordTask3:completion?(IMP)RecordTask:(IMP)RecordTaskWithoutCompletion);
            InstrumentedFactories++;
        }
        free(methods);
    }
    free(classes);
}

static void ExerciseRequests(void) {
    NSMutableDictionary *report=[NSMutableDictionary dictionary];
    __block NSUInteger completions=0;
    __block BOOL callbackValues=YES;
    __block NSUInteger progressCalls=0;
    __block NSUInteger expected=12;
    @try {
        id networking=(id)objc_getClass("SogouNetworking");
        NSDictionary *policy=HaoGouOfflineNetworkStatus();
        if ([policy[@"transport_methods"] unsignedIntegerValue]!=12) @throw [NSException exceptionWithName:@"MissingOfflineTransports" reason:nil userInfo:nil];
        BOOL preferences=getenv("HAOGOU_NETWORK_PREFS")!=nullptr;
        report[@"policy"]=policy;
        NSString *sealed=[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Info.plist"];
        errno=0;
        int descriptor=open(sealed.fileSystemRepresentation,O_WRONLY);
        BOOL sealedWritesDenied=descriptor<0 && (errno==EPERM || errno==EACCES);
        if (descriptor>=0) close(descriptor);
        report[@"program_bundle_writes_denied"]=@(sealedWritesDenied);
        report[@"instrumented_task_factories"]=@(InstrumentedFactories);
        report[@"task_factory_calls_at_startup"]=@(__atomic_load_n(&TaskFactoryCalls,__ATOMIC_RELAXED));
        void (^pair)(id,NSError *)=^(id result,NSError *error){
            completions++;
            callbackValues &= result==nil && [error.domain isEqual:NSURLErrorDomain] && error.code==NSURLErrorNotConnectedToInternet;
        };
        void (^triple)(id,NSURLResponse *,NSError *)=^(id result,NSURLResponse *response,NSError *error){
            completions++;
            callbackValues &= result==nil && response==nil && [error.domain isEqual:NSURLErrorDomain] && error.code==NSURLErrorNotConnectedToInternet;
        };
        void (^progress)(id)=^(id value){progressCalls++;};
        id url=@"https://offline.invalid/fixture";
        NSDictionary *empty=@{};
        using Pair3=void(*)(id,SEL,id,id,id,id);
        using Data4=void(*)(id,SEL,id,id,id,id,id);
        using Data7=void(*)(id,SEL,id,id,id,id,id,id,id,id);
        for (const char *name:{"sendPostRequest:parameters:header:completeDictHandler:","sendGetRequest:parameters:header:completionHandler:","sendPostRequestBySync:parameters:header:completionHandler:"}) {
            ((Pair3)objc_msgSend)(networking,sel_registerName(name),url,empty,empty,pair);
        }
        report[@"synchronous_callback_completed"]=@(completions==1);
        for (const char *name:{"sendPostRequest:parameters:header:completeDataHandler:","sendPostRequestByEW:header:postData:completionHandler:","sendRequestWithoutGzipByEW:header:postData:completionHandler:"}) {
            ((Pair3)objc_msgSend)(networking,sel_registerName(name),url,empty,empty,triple);
        }
        ((Data4)objc_msgSend)(networking,sel_registerName("sendPostRequest:parameters:header:bodyData:completeDataHandler:"),url,empty,empty,[NSData data],triple);
        ((Data4)objc_msgSend)(networking,sel_registerName("sendGetRequest:parameters:progress:header:completeDataHandler:"),url,empty,progress,empty,triple);
        ((Data7)objc_msgSend)(networking,sel_registerName("sendUploadMutiPartRequest:parameters:boundary:header:fileName:fileData:progress:completionHandler:"),url,empty,@"fixture",empty,@"fixture",[NSData data],progress,triple);
        ((Data7)objc_msgSend)(networking,sel_registerName("sendUploadMutiPartRequestByEW:domainUrl:parameters:header:boundary:fileName:fileData:completionHandler:"),url,url,empty,empty,@"fixture",@"fixture",[NSData data],triple);
        id task=((id(*)(id,SEL,id,id,id,id,id,id))objc_msgSend)(networking,sel_registerName("downloadFileWithURL:targetPath:header:resumeData:progress:completionHandler:"),url,@"fixture",empty,nil,progress,triple);
        report[@"download_task_absent"]=@(task==nil);
        ((Pair3)objc_msgSend)(networking,sel_registerName("downloadDataWithURL:header:progress:completionHandler:"),url,empty,progress,triple);
        BOOL nativeGuards=YES;
        if (!preferences) {
            id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
            ((void(*)(id,SEL,int,id))objc_msgSend)(config,sel_registerName("setIntObject:forKey:"),1,@"keyEnableCloudRequest");
            id engine=Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine");
            id py=Object(engine,"pyEngine");
            ((void(*)(id,SEL))objc_msgSend)(py,sel_registerName("reloadUserPreferenceSettings"));
            nativeGuards &= !((BOOL(*)(id,SEL))objc_msgSend)(py,sel_registerName("enableCloudRequest"));
            id manager=Object(Object((id)objc_getClass("SGInputManager"),"alloc"),"init");
            for (const char *name:{"needRequestCloudCandidate","needShowCloudWaiting"})
                nativeGuards &= !((BOOL(*)(id,SEL))objc_msgSend)(manager,sel_registerName(name));
            for (const char *name:{"shouldFetchCloudCandidates:","shouldFetchCloudParam:"})
                nativeGuards &= !((BOOL(*)(id,SEL,NSInteger))objc_msgSend)(manager,sel_registerName(name),0);
            id cloud=Object(Object((id)objc_getClass("SGCloudInputManager"),"alloc"),"init");
            void (^cloudComplete)(NSData *,double,NSError *)=^(NSData *data,double cost,NSError *error){
                completions++;
                callbackValues &= data==nil && cost==0.0 && [error.domain isEqual:NSURLErrorDomain] && error.code==NSURLErrorNotConnectedToInternet;
            };
            ((void(*)(id,SEL,id,id))objc_msgSend)(cloud,sel_registerName("sendMergedCloudRequestData:callBack:"),nil,cloudComplete);
            ((void(*)(id,SEL,id,id,id))objc_msgSend)((id)objc_getClass("SGSkinCheckManager"),sel_registerName("fetchSkinDownloadInfoWithSkinID:sgIDStr:completion:"),@"fixture",@"fixture",pair);
            expected+=2;
            id experiments=Object(Object((id)objc_getClass("TabRequestExpInfoLoader"),"alloc"),"init");
            void (^experimentComplete)(NSDictionary *,NSMutableArray *,id,BOOL,NSError *)=^(NSDictionary *values,NSMutableArray *removed,id control,BOOL replace,NSError *error){
                completions++;
                callbackValues &= values==nil && removed==nil && control==nil && !replace && [error.domain isEqual:NSURLErrorDomain] && error.code==NSURLErrorNotConnectedToInternet;
            };
            ((void(*)(id,SEL,id,id))objc_msgSend)(experiments,sel_registerName("refreshExpDataWithExpName:callback:"),@"fixture",experimentComplete);
            expected++;
            for (const char *name:{"fetchSkinRecommendInfo","verifyUserCurrentPayedSkin","verifyUserCurrentPayedCursor","checkCurrentSkinUpdate","checkTopSopStatusViewRecommend"})
                ((void(*)(id,SEL))objc_msgSend)((id)objc_getClass("SGSkinCheckManager"),sel_registerName(name));
            ((void(*)(id,SEL))objc_msgSend)(manager,sel_registerName("disableCloudRequestAndTimer"));
        }
        report[@"cloud_guards_off_with_enabled_stored_setting"]=@(nativeGuards);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,12*NSEC_PER_SEC),dispatch_get_main_queue(),^{
            unsigned long before=__atomic_load_n(&TaskFactoryCalls,__ATOMIC_RELAXED);
            id canary=[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:@"https://offline.invalid/canary"] completionHandler:^(NSData *data,NSURLResponse *response,NSError *error){}];
            unsigned long after=__atomic_load_n(&TaskFactoryCalls,__ATOMIC_RELAXED);
            report[@"task_factory_calls_after_disabled_paths"]=@(before);
            report[@"task_factory_canary_recorded"]=@(after==before+1 && canary==nil);
            report[@"completion_calls"]=@(completions);
            report[@"expected_completion_calls"]=@(expected);
            report[@"progress_calls"]=@(progressCalls);
            report[@"inet_connect_calls"]=@(__atomic_load_n(&InetCalls,__ATOMIC_RELAXED));
            report[@"task_factory_call_stacks"]=TaskStacks ?: @[];
            report[@"callback_values_valid"]=@(callbackValues);
            report[@"passed"]=@(sealedWritesDenied && nativeGuards && callbackValues && completions==expected && progressCalls==0 && before==0 && after==1 && canary==nil &&
                [report[@"synchronous_callback_completed"] boolValue] && [report[@"download_task_absent"] boolValue] && __atomic_load_n(&InetCalls,__ATOMIC_RELAXED)==0);
            report[@"scope"]=@"isolated startup, forced legacy requests and 12-second idle; listed NSURLSession/AF factories record and deny, canary excluded; DNS and system-service traffic not observed";
            NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_NETWORK_REPORT")];
            [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
        });
    } @catch (NSException *exception) {
        report[@"passed"]=@NO;
        report[@"exception_name"]=exception.name;
        NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_NETWORK_REPORT")];
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
    }
}

__attribute__((constructor)) static void InstallNetworkProbe(void) {
    @autoreleasepool {
        InstallFactoryCounters();
        class_replaceMethod([NSWindow class],sel_registerName("makeKeyAndOrderFront:"),(IMP)HideWindow,"v@:@");
        class_replaceMethod([NSWindow class],sel_registerName("orderFront:"),(IMP)HideWindow,"v@:@");
        class_replaceMethod([NSWindow class],sel_registerName("orderFrontRegardless"),(IMP)HideKeyWindow,"v@:");
        class_replaceMethod([NSWindow class],sel_registerName("makeKeyWindow"),(IMP)HideKeyWindow,"v@:");
        class_replaceMethod([NSApplication class],sel_registerName("activateIgnoringOtherApps:"),(IMP)KeepFocus,"v@:B");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{ExerciseRequests();});
    }
}
