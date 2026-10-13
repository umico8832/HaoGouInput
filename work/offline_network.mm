#import "offline_network.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <cstring>
#include <unistd.h>

using PairCompletion = void (^)(id, NSError *);
using DataCompletion = void (^)(id, NSURLResponse *, NSError *);
using CloudCompletion = void (^)(NSData *, double, NSError *);
using ExperimentCompletion = void (^)(NSDictionary *, NSMutableArray *, id, BOOL, NSError *);

static NSUInteger InstalledTransports;
static NSUInteger InstalledCloudTransports;
static NSUInteger InstalledSkinTransports;
static NSUInteger InstalledExperimentTransports;
static unsigned long DeniedRequests;
static unsigned long CompletedRequests;

static NSError *OfflineError(void) {
    return [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet
        userInfo:@{NSLocalizedDescriptionKey:@"好狗输入法仅使用本地功能。"}];
}

static void CompletePair(PairCompletion completion, BOOL synchronous=NO) {
    __atomic_add_fetch(&DeniedRequests,1,__ATOMIC_RELAXED);
    if (!completion) return;
    void (^finish)(void)=^{
        __atomic_add_fetch(&CompletedRequests,1,__ATOMIC_RELAXED);
        completion(nil,OfflineError());
    };
    if (synchronous) finish();
    else dispatch_async(dispatch_get_main_queue(),finish);
}

static void CompleteData(DataCompletion completion) {
    __atomic_add_fetch(&DeniedRequests,1,__ATOMIC_RELAXED);
    if (!completion) return;
    dispatch_async(dispatch_get_main_queue(),^{
        __atomic_add_fetch(&CompletedRequests,1,__ATOMIC_RELAXED);
        completion(nil,nil,OfflineError());
    });
}

static void DenyPair3(id object, SEL selector, id a, id b, id c, PairCompletion completion) {
    CompletePair(completion,selector==sel_registerName("sendPostRequestBySync:parameters:header:completionHandler:"));
}
static void DenyData3(id object, SEL selector, id a, id b, id c, DataCompletion completion) {
    CompleteData(completion);
}
static void DenyData4(id object, SEL selector, id a, id b, id c, id d, DataCompletion completion) {
    CompleteData(completion);
}
static void DenyData7(id object, SEL selector, id a, id b, id c, id d, id e, id f, id g, DataCompletion completion) {
    CompleteData(completion);
}
static id DenyDownload(id object, SEL selector, id a, id b, id c, id d, id progress, DataCompletion completion) {
    CompleteData(completion);
    return nil;
}
static void DenyCloud(id object, SEL selector, id data, CloudCompletion completion) {
    ((void(*)(id,SEL))objc_msgSend)(object,sel_registerName("cancelCloudRequest"));
    __atomic_add_fetch(&DeniedRequests,1,__ATOMIC_RELAXED);
    if (!completion) return;
    dispatch_async(dispatch_get_main_queue(),^{
        __atomic_add_fetch(&CompletedRequests,1,__ATOMIC_RELAXED);
        completion(nil,0.0,OfflineError());
    });
}
static void DenySkinInfo(id object, SEL selector, id skin, id user, PairCompletion completion) {
    CompletePair(completion);
}
static void DenyExperiment(id object,SEL selector,id experiment,ExperimentCompletion completion) {
    __atomic_add_fetch(&DeniedRequests,1,__ATOMIC_RELAXED);
    if (!completion) return;
    dispatch_async(dispatch_get_main_queue(),^{
        __atomic_add_fetch(&CompletedRequests,1,__ATOMIC_RELAXED);
        completion(nil,nil,nil,NO,OfflineError());
    });
}

static void Replace(Class type, const char *selector, const char *encoding, IMP replacement) {
    Method method=class_getInstanceMethod(type,sel_registerName(selector));
    if (!method || strcmp(method_getTypeEncoding(method),encoding)!=0) _exit(74);
    method_setImplementation(method,replacement);
}

void HaoGouInstallOfflineNetwork(void) {
    Class networking=object_getClass(objc_getClass("SogouNetworking"));
    if (!networking) _exit(74);
    struct Transport { const char *selector; const char *encoding; IMP replacement; };
    const Transport transports[]={
        {"sendPostRequest:parameters:header:completeDictHandler:","v48@0:8@16@24@32@?40",(IMP)DenyPair3},
        {"sendPostRequest:parameters:header:completeDataHandler:","v48@0:8@16@24@32@?40",(IMP)DenyData3},
        {"sendPostRequest:parameters:header:bodyData:completeDataHandler:","v56@0:8@16@24@32@40@?48",(IMP)DenyData4},
        {"sendGetRequest:parameters:progress:header:completeDataHandler:","v56@0:8@16@24@?32@40@?48",(IMP)DenyData4},
        {"sendGetRequest:parameters:header:completionHandler:","v48@0:8@16@24@32@?40",(IMP)DenyPair3},
        {"sendPostRequestBySync:parameters:header:completionHandler:","v48@0:8@16@24@32@?40",(IMP)DenyPair3},
        {"sendPostRequestByEW:header:postData:completionHandler:","v48@0:8@16@24@32@?40",(IMP)DenyData3},
        {"sendRequestWithoutGzipByEW:header:postData:completionHandler:","v48@0:8@16@24@32@?40",(IMP)DenyData3},
        {"sendUploadMutiPartRequest:parameters:boundary:header:fileName:fileData:progress:completionHandler:","v80@0:8@16@24@32@40@48@56@?64@?72",(IMP)DenyData7},
        {"sendUploadMutiPartRequestByEW:domainUrl:parameters:header:boundary:fileName:fileData:completionHandler:","v80@0:8@16@24@32@40@48@56@64@?72",(IMP)DenyData7},
        {"downloadFileWithURL:targetPath:header:resumeData:progress:completionHandler:","@64@0:8@16@24@32@40@?48@?56",(IMP)DenyDownload},
        {"downloadDataWithURL:header:progress:completionHandler:","v48@0:8@16@24@?32@?40",(IMP)DenyData3},
    };
    for (const auto &transport:transports) {
        Replace(networking,transport.selector,transport.encoding,transport.replacement);
        InstalledTransports++;
    }
#ifndef SG_OFF_PREFERENCES
    Replace(objc_getClass("SGCloudInputManager"),"sendMergedCloudRequestData:callBack:","v32@0:8@16@?24",(IMP)DenyCloud);
    InstalledCloudTransports++;
    Replace(object_getClass(objc_getClass("SGSkinCheckManager")),"fetchSkinDownloadInfoWithSkinID:sgIDStr:completion:","v40@0:8@16@24@?32",(IMP)DenySkinInfo);
    InstalledSkinTransports++;
    Replace(objc_getClass("TabRequestExpInfoLoader"),"refreshExpDataWithExpName:callback:","v32@0:8@16@?24",(IMP)DenyExperiment);
    InstalledExperimentTransports++;
#endif
}

NSDictionary *HaoGouOfflineNetworkStatus(void) {
    return @{@"transport_methods":@(InstalledTransports),@"cloud_transport_methods":@(InstalledCloudTransports),
        @"skin_transport_methods":@(InstalledSkinTransports),
        @"experiment_transport_methods":@(InstalledExperimentTransports),
        @"denied_calls":@(__atomic_load_n(&DeniedRequests,__ATOMIC_RELAXED)),
        @"completed_calls":@(__atomic_load_n(&CompletedRequests,__ATOMIC_RELAXED))};
}
