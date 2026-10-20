#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "offline_network.h"
#include <dlfcn.h>
#include <array>
#include <atomic>
#include <map>
#include <memory>
#include <string>
#include <vector>
#include <unistd.h>

static NSDictionary *Symbols;
static std::atomic<unsigned> FactoryCalls{0},ClientCalls{0};
static NSString *Mode;
static void Require(BOOL value,NSString *reason);
@interface HaoGouRequestFixture:NSObject
@property NSString *serverUrl;
@property NSUInteger socketErrors;
- (id)reqDataPkg;
- (void)webSocket:(id)socket didFailWithError:(NSError *)error;
@end
@implementation HaoGouRequestFixture
- (id)reqDataPkg {return self;}
- (void)webSocket:(id)socket didFailWithError:(NSError *)error {
    Require(error.code==NSURLErrorNotConnectedToInternet,@"socket finishes offline");
    self.socketErrors++;
}
@end
static void Require(BOOL value,NSString *reason) {
    if (!value) @throw [NSException exceptionWithName:@"NativeNetworkFailure" reason:reason userInfo:nil];
}
template<typename T> static T Function(NSString *key) {
    NSDictionary *definition=Symbols[key];
    NSString *symbol=definition[@"name"];
    Require([symbol hasPrefix:@"__Z"],@"native symbol definition available");
    void *value=dlsym(RTLD_MAIN_ONLY,symbol.UTF8String+1);
    void *anchor=dlsym(RTLD_MAIN_ONLY,"_ZN16SGHttpClientImplC1Ev");
    Require(anchor!=nullptr,@"native image anchor exported");
    if (!value) value=(unsigned char *)anchor+[definition[@"relative"] longLongValue];
    Dl_info owner{},target{};
    Require(dladdr(anchor,&owner) && dladdr(value,&target) && owner.dli_fbase==target.dli_fbase &&
            *(uint32_t *)value==[definition[@"instruction"] unsignedIntValue],@"native local symbol belongs to the verified executable");
    return reinterpret_cast<T>(value);
}
struct HttpInfo { std::array<unsigned char,256> unused{}; };
struct HttpResult { int code;std::string error,body;std::map<std::string,std::string> headers; };
static_assert(sizeof(HttpResult)==80 && offsetof(HttpResult,error)==8 && offsetof(HttpResult,headers)==56,
              "Pinned ARM64 libc++ HTTP result layout must match");
struct HttpCallback {
    virtual ~HttpCallback()=default;
    virtual void OnError(int,const std::string&)=0;
    virtual void OnHeader(int,const std::map<std::string,std::string>&)=0;
    virtual void OnData(const char*,int)=0;
    virtual void OnSuccess()=0;
};
struct Callback final:HttpCallback {
    unsigned errors=0,other=0;
    int code=0;
    void OnError(int value,const std::string&) override { errors++;code=value; }
    void OnHeader(int,const std::map<std::string,std::string>&) override {other++;}
    void OnData(const char*,int) override {other++;}
    void OnSuccess() override {other++;}
};
struct FileCallback {
    virtual ~FileCallback()=default;
    virtual void OnError(int,const std::string&)=0;
    virtual void OnProgress(int,int)=0;
    virtual void OnSuccess(const std::string&)=0;
};
struct DownloadCallback final:FileCallback {
    unsigned errors=0,other=0;
    int code=0;
    void OnError(int value,const std::string&) override {errors++;code=value;}
    void OnProgress(int,int) override {other++;}
    void OnSuccess(const std::string&) override {other++;}
};
struct Client {
    virtual ~Client()=default;
    virtual void AsyncGet(const HttpInfo&,bool,std::shared_ptr<HttpCallback>){ClientCalls++;}
    virtual void AsyncPost(const HttpInfo&,bool,std::shared_ptr<HttpCallback>){ClientCalls++;}
};
static id UnexpectedTask(id object,SEL selector,id request,id completion) {
    FactoryCalls++;
    if ([Mode isEqual:@"timeout"]) return nil;
    void (^finish)(void)=^{
        if (completion) ((void(^)(id,id,NSError *))completion)(nil,nil,
            [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil]);
    };
    if ([Mode isEqual:@"delayed_response"])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,150*NSEC_PER_MSEC),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),finish);
    else finish();
    return nil;
}
template<typename F> static double Measure(F &&operation) {
    double start=NSProcessInfo.processInfo.systemUptime;
    operation();
    return (NSProcessInfo.processInfo.systemUptime-start)*1000;
}
static void ExerciseNative(NSMutableDictionary *report) {
    alignas(16) unsigned char http[32]={},websocket[32]={};
    Function<void(*)(void*)>(@"http_ctor")(http);
    Function<void(*)(void*)>(@"ws_ctor")(websocket);
    HttpInfo info;
    std::string url="https://offline.invalid/fixture",empty;
    std::map<std::string,std::string> headers;
    std::vector<unsigned char> extra;
    NSMutableArray *cases=[NSMutableArray array];
    for (NSString *mode in @[@"disconnected",@"timeout",@"delayed_response"]) {
        Mode=mode;
        __block double maxTime=0;
        for (BOOL encrypted:{NO,YES}) {
            maxTime=std::max(maxTime,Measure([&]{
                for (NSString *key in @[@"sync_get",@"sync_post"]) {
                    auto result=Function<HttpResult(*)(void*,const HttpInfo&,bool)>(key)(http,info,encrypted);
                    Require(result.code==-1 && !result.error.empty() && result.body.empty() && result.headers.empty(),@"native structured error result initialized");
                }
                for (NSString *key in @[@"async_get",@"async_post"]) {
                    auto callback=std::make_shared<Callback>();
                    Function<void(*)(void*,const HttpInfo&,bool,std::shared_ptr<HttpCallback>)>(key)(http,info,encrypted,callback);
                    Require(callback->errors==1 && callback->code==-1 && callback->other==0 && callback.use_count()==1,@"native async failure completes once without retaining callback");
                    Function<void(*)(void*,const HttpInfo&,bool,std::shared_ptr<HttpCallback>)>(key)(http,info,encrypted,{});
                }
                auto download=std::make_shared<DownloadCallback>();
                bool started=Function<bool(*)(void*,const HttpInfo&,bool,bool,const std::string&,const std::string&,std::shared_ptr<FileCallback>)>(@"http_download")(http,info,encrypted,false,empty,empty,download);
                Require(!started && download->errors==1 && download->code==-1 && !download->other && download.use_count()==1,@"download fails without task or callback retention");
            }));
        }
        maxTime=std::max(maxTime,Measure([&]{
            auto client=std::make_shared<Client>();
            int reason=99,code=314159;
            std::string response="unchanged";
            BOOL success=Function<bool(*)(std::shared_ptr<Client>,const HttpInfo&,int,std::string&,int&,int*)>(@"future_http")(client,info,1,response,reason,&code);
            Require(!success && reason==1 && code==314159 && response=="unchanged" && client.use_count()==1,@"future helper returns native no-client failure without waiting or changing output");
            int length=314159;bool completed=true;
            char *data=Function<char*(*)(bool,bool,int,const std::string&,int,const char*,int&,bool&)>(@"legacy_sync_callback")(false,true,0,url,0,nullptr,length,completed);
            Require(data==nullptr && length==0 && !completed,@"legacy synchronous callback returns empty failure");
            Function<void(*)(void*,const std::string&,const std::map<std::string,std::string>&,const std::vector<unsigned char>*)>(@"websocket_connect")(websocket,url,headers,&extra);
            std::array<unsigned char,256> state{},resource{};
            Require(!Function<bool(*)(void*,void*)>(@"model_update")(nullptr,state.data()),@"remote model update does not inspect or alter local state");
            Require(!Function<bool(*)(void*,void*,const void*)>(@"model_downloader")(nullptr,state.data(),resource.data()),@"remote model downloader unavailable before registration lookup");
            Require(state==std::array<unsigned char,256>{} && resource==std::array<unsigned char,256>{},@"remote model guards preserve local state buffers");
        }));
        Require(maxTime<250 && FactoryCalls.load()==0 && ClientCalls.load()==0,@"no HTTP task, client request or network-result wait");
        [cases addObject:@{@"fault":mode,@"max_ms":@(maxTime),@"task_calls":@(FactoryCalls.load()),@"client_calls":@(ClientCalls.load())}];
    }
    Function<void(*)(void*)>(@"http_dtor")(http);
    Function<void(*)(void*)>(@"ws_dtor")(websocket);
    report[@"native_cases"]=cases;
}
static void ExerciseFallback(NSMutableDictionary *report) {
    id manager=[(id)objc_getClass("AFURLSessionManager") new];
    __block unsigned callbacks=0,progressCalls=0;
    void (^completion)(id,id,NSError*)=^(id first,id second,NSError *error){
        callbacks++;
        Require(!first && !second && error.code==NSURLErrorNotConnectedToInternet,@"AF fallback failure shape");
    };
    void (^progress)(id)=^(id value){progressCalls++;};
    id request=[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://offline.invalid/fixture"]];
    auto one=(id(*)(id,SEL,id,id))objc_msgSend;
    auto two=(id(*)(id,SEL,id,id,id))objc_msgSend;
    auto three=(id(*)(id,SEL,id,id,id,id))objc_msgSend;
    Require(!one(manager,sel_registerName("dataTaskWithRequest:completionHandler:"),request,completion),@"AF data task absent");
    Require(!two(manager,sel_registerName("uploadTaskWithStreamedRequest:progress:completionHandler:"),request,progress,completion),@"AF stream task absent");
    for (const char *name:{"dataTaskWithRequest:uploadProgress:downloadProgress:completionHandler:","uploadTaskWithRequest:fromFile:progress:completionHandler:","uploadTaskWithRequest:fromData:progress:completionHandler:","downloadTaskWithRequest:progress:destination:completionHandler:","downloadTaskWithResumeData:progress:destination:completionHandler:"})
        Require(!three(manager,sel_registerName(name),request,nil,progress,completion),@"AF task absent");
    id tasks=((id(*)(id,SEL,id))objc_msgSend)(manager,sel_registerName("tasksForKeyPath:"),@"dataTasks");
    Require([tasks count]==0 && callbacks==7 && progressCalls==0 && FactoryCalls.load()==0,@"AF callbacks complete immediately without queue wait");
    report[@"fallback_callbacks"]=@(callbacks);
    BOOL preferences=[NSBundle.mainBundle.bundleIdentifier hasSuffix:@".preferences"];
    NSDictionary *policy=HaoGouOfflineNetworkStatus();
    Require([policy[@"system_remote_url_guards"] unsignedIntegerValue]==5,@"remote URL guards installed");
    NSString *fixture=[NSString stringWithUTF8String:getenv("HAOGOU_NATIVE_NETWORK_FIXTURE")];
    NSData *expected=[@"synthetic local resource\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSURL *file=[NSURL fileURLWithPath:fixture];
    Require([[NSData dataWithContentsOfURL:file] isEqual:expected] &&
            [[NSData dataWithContentsOfURL:file options:0 error:nil] isEqual:expected],@"local URL resource reads preserved");
    for (NSString *scheme in @[@"http",@"https",@"ftp"]) {
        NSURL *url=[NSURL URLWithString:[scheme stringByAppendingString:@"://offline.invalid/fixture"]];
        NSError *error=nil;
        Require(![NSData dataWithContentsOfURL:url] && ![NSData dataWithContentsOfURL:url options:0 error:&error] &&
                error.code==NSURLErrorNotConnectedToInternet,@"remote synchronous data reads fail before transport");
        NSURLResponse *response=nil;error=nil;
        Require(![NSURLConnection sendSynchronousRequest:[NSURLRequest requestWithURL:url] returningResponse:&response error:&error] &&
                !response && error.code==NSURLErrorNotConnectedToInternet,@"legacy synchronous connection fails promptly");
    }
    report[@"local_file_reads_preserved"]=@YES;
    HaoGouRequestFixture *socketDelegate=[HaoGouRequestFixture new];
    id socket=((id(*)(id,SEL,id))objc_msgSend)([(id)objc_getClass("SRWebSocket") alloc],sel_registerName("initWithURL:"),[NSURL URLWithString:@"wss://offline.invalid/fixture"]);
    ((void(*)(id,SEL,id))objc_msgSend)(socket,sel_registerName("setDelegate:"),socketDelegate);
    ((void(*)(id,SEL))objc_msgSend)(socket,sel_registerName("open"));
    ((void(*)(id,SEL))objc_msgSend)(socket,sel_registerName("open"));
    Require(socketDelegate.socketErrors==1 && ((NSInteger(*)(id,SEL))objc_msgSend)(socket,sel_registerName("readyState"))==3,@"closed socket emits one terminal error");
    report[@"socket_terminal_errors"]=@(socketDelegate.socketErrors);
    if (!preferences) {
    HaoGouRequestFixture *experiment=[HaoGouRequestFixture new];
    experiment.serverUrl=@"https://offline.invalid/fixture";
    __block unsigned experimentCalls=0;
    void (^experimentCompletion)(id,id,id)=^(id result,id error,id context){
        Require(!result && error && !context,@"native experiment request preserves failure completion");experimentCalls++;
    };
    SEL experimentSelector=sel_registerName("requestWithHttpMethod:completionBlock:");
    IMP experimentMethod=method_getImplementation(class_getInstanceMethod(objc_getClass("TabNetRequestBase"),experimentSelector));
    ((void(*)(id,SEL,id,id))experimentMethod)(experiment,experimentSelector,@"POST",experimentCompletion);
    Require(experimentCalls==1 && FactoryCalls.load()==0,@"experiment transport rejects even a configured server URL");
    report[@"experiment_callbacks"]=@(experimentCalls);
    id provider=[(id)objc_getClass("RDNetworkImpl") new];
    ((void(*)(id,SEL,id,id))objc_msgSend)(provider,sel_registerName("sendRequest:completed:"),nil,completion);
    Require(callbacks==8,@"remote configuration provider finishes with offline error");
    id images=[(id)objc_getClass("SDWebImageDownloader") new];
    __block unsigned imageCallbacks=0;
    void (^imageCompletion)(id,NSData*,NSError*,BOOL)=^(id image,NSData *data,NSError *error,BOOL finished){
        imageCallbacks++;
        Require(!image && !data && finished && error.code==NSURLErrorNotConnectedToInternet,@"remote image completion is final offline failure");
    };
    for (NSString *scheme in @[@"http",@"https",@"ftp"]) {
        NSURL *url=[NSURL URLWithString:[scheme stringByAppendingString:@"://offline.invalid/fixture"]];
        Require(!one(images,sel_registerName("downloadImageWithURL:completed:"),url,imageCompletion),@"remote image task absent");
        Require(!((id(*)(id,SEL,id,NSUInteger,id,id))objc_msgSend)(images,sel_registerName("downloadImageWithURL:options:progress:completed:"),url,0,progress,imageCompletion),@"remote image progress task absent");
        Require(!((id(*)(id,SEL,id,NSUInteger,id,id,id))objc_msgSend)(images,sel_registerName("downloadImageWithURL:options:context:progress:completed:"),url,0,nil,progress,imageCompletion),@"remote image context task absent");
    }
    Require(imageCallbacks==9 && !progressCalls && FactoryCalls.load()==0,@"remote images do not create tasks or drop completions");
    report[@"remote_image_callbacks"]=@(imageCallbacks);
        id cloud=[(id)objc_getClass("SGCloudInputManager") new];
        __block unsigned cloudCallbacks=0;
        report[@"raw_cloud_valid"]=@YES;
        void (^cloudCompletion)(NSData*,double,NSError*)=^(NSData *data,double cost,NSError *error){
            cloudCallbacks++;
            report[@"raw_cloud_valid"]=@([report[@"raw_cloud_valid"] boolValue] && !data && cost==0 && error.code==NSURLErrorNotConnectedToInternet);
            report[@"raw_cloud_callbacks"]=@(cloudCallbacks);
        };
        for (BOOL encrypted:{NO,YES})
            ((void(*)(id,SEL,id,id,BOOL,double,BOOL,NSInteger,id))objc_msgSend)(cloud,sel_registerName("getCloudResultWithCoreData:url:encryptWall:timeoutInterval:newHost:identifier:callBack:"),[NSData data],@"https://offline.invalid/fixture",encrypted,10,NO,0,cloudCompletion);
    }
    report[@"fallback_policy"]=HaoGouOfflineNetworkStatus();
}
__attribute__((constructor)) static void BeginProbe(void) {
    NSString *identity=NSBundle.mainBundle.bundleIdentifier;
    Require([identity rangeOfString:@"^dev\\.ht[0-9]{3}t\\.(inputmethod|preferences)$" options:NSRegularExpressionSearch].location!=NSNotFound,@"test-only process");
    for (const char *selector:{"dataTaskWithRequest:completionHandler:","dataTaskWithURL:completionHandler:","downloadTaskWithURL:completionHandler:"}) {
        Method method=class_getInstanceMethod(NSURLSession.class,sel_registerName(selector));
        Require(method!=nullptr,@"fault-injection task factory available");
        method_setImplementation(method,(IMP)UnexpectedTask);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try {
            Symbols=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[NSString stringWithUTF8String:getenv("HAOGOU_NATIVE_NETWORK_SYMBOLS")]] options:0 error:nil];
            Require(FactoryCalls.load()==0,@"startup does not create a network task");
            ExerciseNative(report);
            ExerciseFallback(report);
            Mode=@"disconnected";
            __block BOOL completed=NO;
            [[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:@"https://offline.invalid/canary"] completionHandler:^(NSData*,NSURLResponse*,NSError*){completed=YES;}];
            Require(FactoryCalls.load()==1 && completed,@"task probe canary effective");
            dispatch_async(dispatch_get_main_queue(),^{
                report[@"passed"]=@([NSBundle.mainBundle.bundleIdentifier hasSuffix:@".preferences"] ||
                    ([report[@"raw_cloud_valid"] boolValue] && [report[@"raw_cloud_callbacks"] unsignedIntegerValue]==2));
                report[@"scope"]=@"isolated native and Objective-C transports; unavailable, withheld and delayed policies; no real HTTP or system keyboard events";
                NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_NATIVE_NETWORK_REPORT")];
                [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
            });
            return;
        } @catch(NSException *exception) {report[@"passed"]=@NO;report[@"failure"]=exception.reason ?: exception.name;}
        report[@"scope"]=@"isolated direct native transports and AF fallback; synthetic unavailable, withheld and delayed result policies; no real HTTP or system keyboard events";
        NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_NATIVE_NETWORK_REPORT")];
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
    });
}
