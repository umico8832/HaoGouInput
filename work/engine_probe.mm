#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <netdb.h>
#include <sys/socket.h>
#include <stdatomic.h>

static unsigned long InetConnectAttempts;
static NSMutableArray *ConnectStacks;

static int ProbeConnect(int socket, const struct sockaddr *address, socklen_t length) {
    if (address && (address->sa_family==AF_INET || address->sa_family==AF_INET6)) {
        __atomic_add_fetch(&InetConnectAttempts,1,__ATOMIC_RELAXED);
        @autoreleasepool {
            void *frames[12];
            int n = backtrace(frames,12);
            NSMutableArray *symbols = [NSMutableArray array];
            for (int i=1;i<n;i++) {
                Dl_info info;
                if (dladdr(frames[i],&info) && info.dli_sname) [symbols addObject:[NSString stringWithUTF8String:info.dli_sname]];
            }
            @synchronized([NSProcessInfo class]) {
                if (!ConnectStacks) ConnectStacks=[NSMutableArray array];
                if (ConnectStacks.count<8) [ConnectStacks addObject:symbols];
            }
        }
    }
    return connect(socket,address,length);
}

__attribute__((used)) static struct { const void *replacement; const void *original; } ConnectInterpose
__attribute__((section("__DATA,__interpose"))) = {(const void *)ProbeConnect,(const void *)connect};

static id SendObject(id object, const char *selector) {
    return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(selector));
}
static void SendVoid(id object, const char *selector) {
    ((void(*)(id,SEL))objc_msgSend)(object,sel_registerName(selector));
}

static NSArray *TypeInput(id engine, NSString *input) {
    SendVoid(engine,"clearInput");
    SendVoid(engine,"reset");
    for (NSUInteger i=0;i<input.length;i++) {
        ((BOOL(*)(id,SEL,id))objc_msgSend)(engine,sel_registerName("addInput:"),[input substringWithRange:NSMakeRange(i,1)]);
        ((void(*)(id,SEL,NSUInteger))objc_msgSend)(engine,sel_registerName("convertWithHint:"),0);
        SendVoid(engine,"updateComposingText");
    }
    id candidates=SendObject(engine,"candidates");
    return [candidates isKindOfClass:[NSArray class]]?[candidates copy]:@[];
}

__attribute__((constructor)) static void ScheduleEngineProbe(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
        @autoreleasepool {
            NSMutableDictionary *report=[NSMutableDictionary dictionary];
            @try {
                id config=SendObject((id)objc_getClass("SGInputConfig"),"sharedInstance");
                report[@"configuration_path"]=SendObject(config,"preferencefilePath") ?: @"";
                report[@"cloud_request_enabled"]=((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),@"keyEnableCloudRequest") ?: @"";
                id engine=SendObject((id)objc_getClass("ConversionEngine"),"sharedConversionEngine");
                id py=SendObject(engine,"pyEngine");
                report[@"engine_class"]=NSStringFromClass([py class]);
                NSMutableArray *cases=[NSMutableArray array];
                for (NSString *input in @[@"nihao",@"zhongguo",@"lixianjingjianceshi"]) {
                    SendVoid(py,"clearInput");
                    SendVoid(py,"reset");
                    BOOL accepted=YES;
                    for (NSUInteger i=0;i<input.length;i++) {
                        NSString *character=[input substringWithRange:NSMakeRange(i,1)];
                        accepted &= ((BOOL(*)(id,SEL,id))objc_msgSend)(py,sel_registerName("addInput:"),character);
                        ((void(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("convertWithHint:"),0);
                        SendVoid(py,"updateComposingText");
                    }
                    id candidates=SendObject(py,"candidates");
                    NSMutableArray *visible=[NSMutableArray array];
                    if ([candidates isKindOfClass:[NSArray class]]) {
                        for (id c in candidates) {
                            if (visible.count>=8) break;
                            if ([c isKindOfClass:[NSString class]]) [visible addObject:c];
                            else [visible addObject:@{ @"class":NSStringFromClass([c class]) }];
                        }
                    }
                    BOOL selected=((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("selectCandidateAtIndex:"),0);
                    id committed=SendObject(py,"committedText");
                    [cases addObject:@{ @"input":input,@"accepted":@(accepted),@"candidate_count":@([candidates respondsToSelector:@selector(count)]?[candidates count]:0),@"candidates":visible,@"selected":@(selected),@"committed":([committed isKindOfClass:[NSString class]]?[committed copy]:@"") }];
                    if (selected) SendVoid(py,"learnWord");
                }
                report[@"cases"]=cases;
                NSString *learningTarget=@"倪浩";
                NSArray *beforeLearning=TypeInput(py,@"nihao");
                report[@"learning_target"]=learningTarget;
                report[@"learning_rank_before"]=@([beforeLearning indexOfObject:learningTarget]);
                if (getenv("SGOFF_TRAIN_LEARNING")) {
                    NSUInteger successfulLessons=0;
                    for (NSUInteger lesson=0;lesson<30;lesson++) {
                        NSArray *candidates=TypeInput(py,@"nihao");
                        NSUInteger index=[candidates indexOfObject:learningTarget];
                        if (index==NSNotFound) break;
                        ((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("selectCandidateAtIndex:"),index);
                        NSString *text=SendObject(py,"committedText");
                        if ([text isEqualToString:learningTarget]) successfulLessons++;
                        SendVoid(py,"learnWord");
                        SendVoid(py,"learnWordDelaySubmit");
                    }
                    SendVoid(py,"syncSaveUsrDict");
                    report[@"learning_successful_lessons"]=@(successfulLessons);
                }
                report[@"learning_rank_after"]=@([TypeInput(py,@"nihao") indexOfObject:learningTarget]);
                SendVoid(py,"clearInput");
                SendVoid(py,"reset");
                NSString *learnedInput=@"li'xian'jing'jian'ce'shi";
                for (NSUInteger i=0;i<learnedInput.length;i++) {
                    ((BOOL(*)(id,SEL,id))objc_msgSend)(py,sel_registerName("addInput:"),[learnedInput substringWithRange:NSMakeRange(i,1)]);
                    ((void(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("convertWithHint:"),0);
                    SendVoid(py,"updateComposingText");
                }
                id learnedCandidates=SendObject(py,"candidates");
                report[@"phrase_before_learning"]=([learnedCandidates isKindOfClass:[NSArray class]]?[learnedCandidates copy]:@[]);
                ((void(*)(id,SEL,id))objc_msgSend)(py,sel_registerName("learn_strWord:"),@"离线精简测试");
                SendVoid(py,"syncSaveUsrDict");
                SendVoid(py,"clearInput");
                SendVoid(py,"reset");
                report[@"status"]=@"completed";
            } @catch (NSException *exception) {
                report[@"status"]=@"exception";
                report[@"exception_name"]=exception.name;
                report[@"exception_reason"]=exception.reason ?: @"";
            }
            report[@"inet_connect_attempts"]=@(__atomic_load_n(&InetConnectAttempts,__ATOMIC_RELAXED));
            report[@"connect_stacks"]=ConnectStacks ?: @[];
            const char *path=getenv("SGOFF_TEST_REPORT");
            if (path) {
                NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
                [data writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
            }
        }
    });
}
