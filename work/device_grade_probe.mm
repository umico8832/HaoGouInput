#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "input_core_adapter.h"
#include <dlfcn.h>
#include <atomic>
#include <array>
#include <future>
#include <functional>
#include <unistd.h>

static NSDictionary *Symbols;
static std::atomic<unsigned> FaultCalls{0},FaultCallsOnMain{0};
static NSString *FaultMode;
static const useconds_t FaultTag=123457;
static int ModelFaultSleep(useconds_t duration) {
    if (duration!=FaultTag) return usleep(duration);
    FaultCalls++;
    if (NSThread.isMainThread) FaultCallsOnMain++;
    if ([FaultMode isEqual:@"disconnected"]) return 0;
    auto promise=std::make_shared<std::promise<void>>();
    auto future=promise->get_future();
    if ([FaultMode isEqual:@"delayed_response"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,200*NSEC_PER_MSEC),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{promise->set_value();});
    }
    future.wait_for(std::chrono::milliseconds(300));
    return 0;
}
__attribute__((used)) static struct {const void *replacement;const void *original;} SleepInterpose
__attribute__((section("__DATA,__interpose")))={(const void *)ModelFaultSleep,(const void *)usleep};

static void Require(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:@"DeviceGradeVerificationFailure" reason:reason userInfo:nil];
}
template<typename T> static T Function(NSString *name) {
    NSString *symbol=Symbols[name];
    Require([symbol isKindOfClass:NSString.class] && [symbol hasPrefix:@"__Z"],@"native symbol name unavailable");
    void *address=dlsym(RTLD_MAIN_ONLY,symbol.UTF8String+1);
    Require(address!=nullptr,[NSString stringWithFormat:@"native symbol not exported: %@",name]);
    return reinterpret_cast<T>(address);
}
static NSArray *InputResults(HaoGouInputCore *core) {
    NSMutableArray *results=[NSMutableArray array];
    for (NSString *input in @[@"nihao",@"zhongguo",@"beijing",@"jintiantianqihenhao",@"xi'an",@"abc123"]) {
        NSError *error=nil;
        Require([core resetWithError:&error] && [core appendInput:input error:&error],@"native input accepted");
        NSArray *candidates=[core candidatesWithError:&error];
        NSString *committed=[core selectCandidateAtIndex:0 error:&error];
        Require(candidates && ([input isEqual:@"abc123"] || (candidates.count && committed)),
                [NSString stringWithFormat:@"native candidates and selection available: %@ (error %ld)",input,(long)error.code]);
        [results addObject:@{@"input":input,@"candidates":candidates,@"selected":@(committed!=nil),@"committed":committed ?: @""}];
    }
    Require([core resetWithError:nil],@"composition cleared");
    return results;
}
static double Measure(void (^operation)(void)) {
    NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;
    operation();
    return (NSProcessInfo.processInfo.systemUptime-start)*1000;
}
__attribute__((constructor)) static void BeginDeviceGradeProbe(void) {
    NSString *identity=NSBundle.mainBundle.bundleIdentifier;
    if (!identity.length || [identity rangeOfString:@"^dev\\.ht[0-9]{3}t\\.inputmethod$" options:NSRegularExpressionSearch].location==NSNotFound) _exit(65);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        NSString *stage=@"symbols";
        @try {
            NSString *symbolPath=[NSString stringWithUTF8String:getenv("HAOGOU_DEVICE_SYMBOLS")];
            Symbols=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:symbolPath] options:0 error:nil];
            BOOL baseline=getenv("HAOGOU_DEVICE_BASELINE")!=nullptr;
            stage=@"input baseline";
            HaoGouInputCore *core=[HaoGouInputCore attachWithError:nil];
            Require(core!=nil,@"native engine initialized");
            NSArray *before=InputResults(core);
            void *parameters=Function<void*(*)()>(@"parameters")();
            void *manager=Function<void*(*)()>(@"manager")();
            Require(parameters && manager,@"native model state available");
            Function<void(*)(void *,int)>(@"enable_grade")(parameters,1);
            using ModelCallback=std::function<bool(std::function<bool()>)>;
            static_assert(sizeof(ModelCallback)==32,"native libc++ function ABI must match");
            auto callback=Function<ModelCallback(*)(void*)>(@"get_callback")(parameters);
            Require(bool(callback),@"native synchronous model callback installed");
            report[@"native_model_callback_present"]=@YES;
            report[@"native_logic_available"]=@(Function<void*(*)()>(@"logic")()!=nullptr);
            report[@"test_device_model_enabled"]=@YES;
            report[@"system_client_lifecycle_verified"]=@NO;
            NSMutableArray *cases=[NSMutableArray array];
            for (NSString *mode in @[@"disconnected",@"timeout",@"delayed_response"]) {
                FaultMode=mode;
                for (BOOL async : {NO,YES}) {
                    stage=[NSString stringWithFormat:@"%@-%d",mode,async];
                    Function<void(*)(void *,bool)>(@"async_load")(parameters,async);
                    unsigned prior=FaultCalls.load();
                    double checkMax=0,showMax=0,hideMax=0;
                    for (unsigned cycle=0;cycle<3;cycle++) {
                        checkMax=std::max(checkMax,Measure(^{Function<void(*)(void*)>(@"check")(manager);}));
                        showMax=std::max(showMax,Measure(^{Function<void(*)()>(@"show")();}));
                        hideMax=std::max(hideMax,Measure(^{Function<void(*)()>(@"hide")();}));
                    }
                    unsigned calls=FaultCalls.load()-prior;
                    if (baseline) {
                        Require(calls>0,@"baseline reaches the injected device assessment");
                        if (![mode isEqual:@"disconnected"]) Require(checkMax>=180,@"baseline waits for the injected network result");
                    } else {
                        Require(calls==0,@"offline activation skips device network assessment");
                        Require(checkMax<250 && showMax<250 && hideMax<250,@"native activation and deactivation return promptly");
                    }
                    [cases addObject:@{@"fault":mode,@"native_async_flag":@(async),@"fault_calls":@(calls),
                        @"model_check_max_ms":@(checkMax),@"keyboard_show_max_ms":@(showMax),@"keyboard_hide_max_ms":@(hideMax)}];
                }
            }
            report[@"cases"]=cases;
            report[@"fault_calls"]=@(FaultCalls.load());
            report[@"fault_calls_on_main"]=@(FaultCallsOnMain.load());
            if (!baseline) {
                stage=@"request guard";
                void *grader=Function<void*(*)()>(@"grader")();
                std::array<unsigned char,128> context{};
                int grade=314159;
                BOOL accepted=Function<bool(*)(void*,int,const void*,int*)>(@"request")(grader,1,context.data(),&grade);
                Require(!accepted && grade==314159,@"rejected requests preserve the caller's cached-grade fallback");
                report[@"request_failure_preserves_grade"]=@YES;
            }
            stage=@"input consistency";
            Require([InputResults(core) isEqual:before],@"input candidates and commits survive model lifecycle checks");
            report[@"input_results"]=before;
            report[@"passed"]=@YES;
            report[@"baseline"]=@(baseline);
        } @catch(NSException *exception) {
            report[@"passed"]=@NO;report[@"stage"]=stage;report[@"failure"]=exception.reason ?: exception.name;
        }
        report[@"personal_data_read"]=@NO;
        report[@"system_keyboard_events"]=@NO;
        report[@"fault_layer"]=@"synthetic device-assessment wait injected into the isolated native process; no real HTTP payload";
        NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_DEVICE_REPORT")];
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
    });
}
