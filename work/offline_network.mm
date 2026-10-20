#import "offline_network.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <cstring>
#include <unistd.h>

using PairCompletion = void (^)(id, NSError *);
using DataCompletion = void (^)(id, NSURLResponse *, NSError *);
using CloudCompletion = void (^)(NSData *, double, NSError *);
using ExperimentCompletion = void (^)(NSDictionary *, NSMutableArray *, id, BOOL, NSError *);
using ImageCompletion = void (^)(NSImage *,NSData *,NSError *,BOOL);

static NSUInteger InstalledTransports;
static NSUInteger InstalledCloudTransports;
static NSUInteger InstalledSkinTransports;
static NSUInteger InstalledExperimentTransports;
static NSUInteger InstalledFallbackTransports;
static NSUInteger InstalledSystemGuards;
static IMP OriginalImage1,OriginalImage3,OriginalImage4;
static IMP OriginalURLData,OriginalURLDataOptions,OriginalSyncConnection,OriginalOpenURL,OriginalOpenOptions;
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

static id DenyTask(DataCompletion completion) {
    __atomic_add_fetch(&DeniedRequests,1,__ATOMIC_RELAXED);
    if (completion) {
        __atomic_add_fetch(&CompletedRequests,1,__ATOMIC_RELAXED);
        completion(nil,nil,OfflineError());
    }
    return nil;
}
static id DenyTask1(id object,SEL selector,id request,DataCompletion completion) {
    return DenyTask(completion);
}
static id DenyTask2(id object,SEL selector,id request,id progress,DataCompletion completion) {
    return DenyTask(completion);
}
static id DenyTask3(id object,SEL selector,id request,id first,id second,DataCompletion completion) {
    return DenyTask(completion);
}
static id EmptyTasks(id object,SEL selector,id key) { return @[]; }
static void DenyProvider(id object,SEL selector,id request,DataCompletion completion) {
    DenyTask(completion);
}
static void DenyRawCloud(id object,SEL selector,id data,id url,BOOL encrypted,double timeout,
                        BOOL newHost,NSInteger identifier,CloudCompletion completion) {
    DenyCloud(object,selector,data,completion);
}
static BOOL IsRemoteImage(NSURL *url) {
    return [@[@"http",@"https",@"ftp"] containsObject:url.scheme.lowercaseString];
}
static id DenyImage(ImageCompletion completion) {
    __atomic_add_fetch(&DeniedRequests,1,__ATOMIC_RELAXED);
    if (completion) {
        __atomic_add_fetch(&CompletedRequests,1,__ATOMIC_RELAXED);
        completion(nil,nil,OfflineError(),YES);
    }
    return nil;
}
static id LocalImage1(id object,SEL selector,NSURL *url,ImageCompletion completion) {
    if (IsRemoteImage(url)) return DenyImage(completion);
    return ((id(*)(id,SEL,id,id))OriginalImage1)(object,selector,url,completion);
}
static id LocalImage3(id object,SEL selector,NSURL *url,NSUInteger options,id progress,ImageCompletion completion) {
    if (IsRemoteImage(url)) return DenyImage(completion);
    return ((id(*)(id,SEL,id,NSUInteger,id,id))OriginalImage3)(object,selector,url,options,progress,completion);
}
static id LocalImage4(id object,SEL selector,NSURL *url,NSUInteger options,id context,id progress,ImageCompletion completion) {
    if (IsRemoteImage(url)) return DenyImage(completion);
    return ((id(*)(id,SEL,id,NSUInteger,id,id,id))OriginalImage4)(object,selector,url,options,context,progress,completion);
}
static id LocalURLData(id object,SEL selector,NSURL *url) {
    if (IsRemoteImage(url)) return nil;
    return ((id(*)(id,SEL,id))OriginalURLData)(object,selector,url);
}
static id LocalURLDataOptions(id object,SEL selector,NSURL *url,NSUInteger options,NSError **error) {
    if (IsRemoteImage(url)) {if (error) *error=OfflineError();return nil;}
    return ((id(*)(id,SEL,id,NSUInteger,NSError **))OriginalURLDataOptions)(object,selector,url,options,error);
}
static id LocalSyncConnection(id object,SEL selector,NSURLRequest *request,NSURLResponse **response,NSError **error) {
    if (IsRemoteImage(request.URL)) {
        if (response) *response=nil;
        if (error) *error=OfflineError();
        return nil;
    }
    return ((id(*)(id,SEL,id,NSURLResponse **,NSError **))OriginalSyncConnection)(object,selector,request,response,error);
}
static BOOL LocalOpenURL(id object,SEL selector,NSURL *url) {
    if (IsRemoteImage(url)) return NO;
    return ((BOOL(*)(id,SEL,id))OriginalOpenURL)(object,selector,url);
}
static id LocalOpenOptions(id object,SEL selector,NSURL *url,NSUInteger options,id config,NSError **error) {
    if (IsRemoteImage(url)) {if (error) *error=OfflineError();return nil;}
    return ((id(*)(id,SEL,id,NSUInteger,id,NSError **))OriginalOpenOptions)(object,selector,url,options,config,error);
}

static void Replace(Class type, const char *selector, const char *encoding, IMP replacement) {
    Method method=class_getInstanceMethod(type,sel_registerName(selector));
    if (!method || strcmp(method_getTypeEncoding(method),encoding)!=0) _exit(74);
    method_setImplementation(method,replacement);
}
static IMP ReplaceKeepingOriginal(Class type,const char *selector,const char *encoding,IMP replacement) {
    Method method=class_getInstanceMethod(type,sel_registerName(selector));
    if (!method || strcmp(method_getTypeEncoding(method),encoding)!=0) _exit(74);
    return method_setImplementation(method,replacement);
}
static IMP ReplaceSystem(Class type,const char *selector,NSArray<NSString *> *arguments,char result,IMP replacement) {
    Method method=class_getInstanceMethod(type,sel_registerName(selector));
    if (!method) _exit(74);
    NSMethodSignature *signature=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (signature.numberOfArguments!=arguments.count+2 || signature.methodReturnType[0]!=result) _exit(74);
    for (NSUInteger index=0;index<arguments.count;index++) {
        const char *actual=[signature getArgumentTypeAtIndex:index+2];
        while (*actual && strchr("rnNoORV",*actual)) actual++;
        if (strncmp(actual,arguments[index].UTF8String,arguments[index].length)!=0) _exit(74);
    }
    InstalledSystemGuards++;
    return method_setImplementation(method,replacement);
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
    Class af=objc_getClass("AFURLSessionManager");
    const Transport fallback[]={
        {"dataTaskWithRequest:completionHandler:","@32@0:8@16@?24",(IMP)DenyTask1},
        {"dataTaskWithRequest:uploadProgress:downloadProgress:completionHandler:","@48@0:8@16@?24@?32@?40",(IMP)DenyTask3},
        {"uploadTaskWithRequest:fromFile:progress:completionHandler:","@48@0:8@16@24@?32@?40",(IMP)DenyTask3},
        {"uploadTaskWithRequest:fromData:progress:completionHandler:","@48@0:8@16@24@?32@?40",(IMP)DenyTask3},
        {"uploadTaskWithStreamedRequest:progress:completionHandler:","@40@0:8@16@?24@?32",(IMP)DenyTask2},
        {"downloadTaskWithRequest:progress:destination:completionHandler:","@48@0:8@16@?24@?32@?40",(IMP)DenyTask3},
        {"downloadTaskWithResumeData:progress:destination:completionHandler:","@48@0:8@16@?24@?32@?40",(IMP)DenyTask3},
        {"tasksForKeyPath:","@24@0:8@16",(IMP)EmptyTasks},
    };
    for (const auto &transport:fallback) {
        Replace(af,transport.selector,transport.encoding,transport.replacement);
        InstalledFallbackTransports++;
    }
    OriginalURLData=ReplaceSystem(object_getClass(NSData.class),"dataWithContentsOfURL:",@[@"@"],'@',(IMP)LocalURLData);
    OriginalURLDataOptions=ReplaceSystem(object_getClass(NSData.class),"dataWithContentsOfURL:options:error:",@[@"@",@"Q",@"^@"],'@',(IMP)LocalURLDataOptions);
    OriginalSyncConnection=ReplaceSystem(object_getClass(NSURLConnection.class),"sendSynchronousRequest:returningResponse:error:",@[@"@",@"^@",@"^@"],'@',(IMP)LocalSyncConnection);
    OriginalOpenURL=ReplaceSystem(NSWorkspace.class,"openURL:",@[@"@"],'B',(IMP)LocalOpenURL);
    OriginalOpenOptions=ReplaceSystem(NSWorkspace.class,"openURL:options:configuration:error:",@[@"@",@"Q",@"@",@"^@"],'@',(IMP)LocalOpenOptions);
#ifndef SG_OFF_PREFERENCES
    Replace(objc_getClass("RDNetworkImpl"),"sendRequest:completed:","v32@0:8@16@?24",(IMP)DenyProvider);
    Class images=objc_getClass("SDWebImageDownloader");
    OriginalImage1=ReplaceKeepingOriginal(images,"downloadImageWithURL:completed:","@32@0:8@16@?24",(IMP)LocalImage1);
    OriginalImage3=ReplaceKeepingOriginal(images,"downloadImageWithURL:options:progress:completed:","@48@0:8@16Q24@?32@?40",(IMP)LocalImage3);
    OriginalImage4=ReplaceKeepingOriginal(images,"downloadImageWithURL:options:context:progress:completed:","@56@0:8@16Q24@32@?40@?48",(IMP)LocalImage4);
    InstalledFallbackTransports+=4;
    Replace(objc_getClass("SGCloudInputManager"),"sendMergedCloudRequestData:callBack:","v32@0:8@16@?24",(IMP)DenyCloud);
    InstalledCloudTransports++;
    Replace(objc_getClass("SGCloudInputManager"),"getCloudResultWithCoreData:url:encryptWall:timeoutInterval:newHost:identifier:callBack:","v64@0:8@16@24B32d36B44q48@?56",(IMP)DenyRawCloud);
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
        @"fallback_transport_methods":@(InstalledFallbackTransports),
        @"system_remote_url_guards":@(InstalledSystemGuards),
        @"denied_calls":@(__atomic_load_n(&DeniedRequests,__ATOMIC_RELAXED)),
        @"completed_calls":@(__atomic_load_n(&CompletedRequests,__ATOMIC_RELAXED))};
}
