#import "input_core_adapter.h"
#import <objc/message.h>
#import <objc/runtime.h>

static id Object(id receiver,const char *selector) { return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector)); }
static void Action(id receiver,const char *selector) { ((void(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector)); }
static NSDictionary *RawCase(id py,NSString *input,BOOL deleteLast=NO) {
    Action(py,"clearInput"); Action(py,"reset");
    BOOL accepted=YES;
    for (NSUInteger i=0;i<input.length;i++) {
        accepted &= ((BOOL(*)(id,SEL,id))objc_msgSend)(py,sel_registerName("addInput:"),[input substringWithRange:NSMakeRange(i,1)]);
        ((void(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("convertWithHint:"),0);
        Action(py,"updateComposingText");
    }
    if (deleteLast) {
        Action(py,"deleteBackward");
        ((void(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("convertWithHint:"),0);
        Action(py,"updateComposingText");
    }
    NSArray *candidates=[Object(py,"candidates") copy];
    BOOL selected=((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("selectCandidateAtIndex:"),0);
    return @{@"accepted":@(accepted),@"candidates":candidates ?: @[],@"selected":@(selected),@"committed":[Object(py,"committedText") copy] ?: @""};
}
static void Require(BOOL passed) {
    if (!passed) @throw [NSException exceptionWithName:@"CoreAdapterVerificationFailed" reason:nil userInfo:nil];
}

__attribute__((constructor)) static void BeginCoreAdapterProbe(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        __block NSString *stage=@"attach";
        @try {
            NSError *error=nil;
            HaoGouInputCore *core=[HaoGouInputCore attachWithError:&error];
            Require(core && !error);
            Require([HaoGouInputCore attachWithError:&error]==core);
            if (getenv("HAOGOU_CORE_RESTART")) {
                Require([core resetWithError:&error] && [core appendInput:@"nihao" error:&error]);
                Require([[core candidatesWithError:&error].firstObject isEqual:@"倪浩"]);
                report[@"learning_survived_restart"]=@YES;
            } else {
                id py=Object(Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine"),"pyEngine");
                NSUInteger checked=0;
                for (NSString *input in @[@"nihao",@"zhongguo",@"beijingtiananmen",@"jintiantianqihenhao",@"woaizhongguo",
                    @"zhongwenshurufa",@"xi'an",@"chang'an",@"chongqing",@"yingwen",@"nihaoshijie",@"shuangpin",@"nh",@"zgrm",@"abc123",@"123",@"hello"]) {
                    stage=[NSString stringWithFormat:@"comparison-%lu",(unsigned long)checked];
                    NSDictionary *expected=RawCase(py,input);
                    Require([core resetWithError:&error]);
                    BOOL accepted=[core appendInput:input error:&error];
                    NSArray *candidates=[core candidatesWithError:&error]; Require(candidates && !error);
                    NSString *committed=[core selectCandidateAtIndex:0 error:&error];
                    NSDictionary *actual=@{@"accepted":@(accepted),@"candidates":candidates,@"selected":@(committed!=nil),@"committed":committed ?: @""};
                    if (![actual isEqual:expected]) report[@"comparison_difference"]=@{@"expected":expected,@"actual":actual};
                    Require([actual isEqual:expected]); checked++;
                }
                report[@"native_comparison_cases"]=@(checked);
                stage=@"partial-selection";
                Require([core resetWithError:&error] && [core appendInput:@"jintiantianqihenhao" error:&error]);
                NSUInteger partialIndex=[[core candidatesWithError:&error] indexOfObject:@"今天天气"];
                Require(partialIndex!=NSNotFound);
                Require(!((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("selectCandidateAtIndex:"),partialIndex));
                NSArray *nativeRemainder=[Object(py,"candidates") copy];
                NSString *nativeRaw=[Object(py,"rawInput") copy];
                Require([core resetWithError:&error] && [core appendInput:@"jintiantianqihenhao" error:&error]);
                Require(![core selectCandidateAtIndex:partialIndex error:&error] && error.code==HaoGouCoreCommitNotReady);
                Require([Object(py,"rawInput") isEqual:nativeRaw]);
                Require([[core candidatesWithError:&error] isEqual:nativeRemainder] && nativeRemainder.count>0);
                Require(![core learnSelectionWithError:&error] && error.code==HaoGouCoreInputRejected);
                NSString *completed=nil;
                for (NSUInteger attempt=0;attempt<8 && !completed;attempt++) {
                    completed=[core selectCandidateAtIndex:0 error:&error];
                    Require(completed || error.code==HaoGouCoreCommitNotReady);
                    if (!completed) Require([core candidatesWithError:&error].count>0);
                }
                Require(completed.length>0 && [completed hasPrefix:@"今天天气"]);
                report[@"partial_selection"]=@{@"pending_error":@(HaoGouCoreCommitNotReady),
                    @"native_remainder_preserved":@YES,@"early_learning_rejected":@YES,@"completed_text":completed};
                stage=@"backspace";
                for (NSString *input in @[@"nihaoa",@"beijingx",@"xi'an"]) {
                    NSDictionary *expected=RawCase(py,input,YES);
                    Require([core resetWithError:&error] && [core appendInput:input error:&error]);
                    Require([core deleteBackwardWithError:&error]);
                    Require([[core candidatesWithError:&error] isEqual:expected[@"candidates"]]);
                    Require([[core selectCandidateAtIndex:0 error:&error] isEqual:expected[@"committed"]]);
                }
                report[@"backspace_comparison_cases"]=@3;
                NSDictionary *original=[core inputConfigurationWithError:&error];
                Require([core applyLocalSettings:@{@"width":@"1"} error:&error]);
                Require(![core applyLocalSettings:@{@"network":@"1"} error:&error]);
                Require([core applyLocalSettings:@{@"width":original[@"keyDefaultShape"]} error:&error]);
                report[@"restricted_configuration_api_passed"]=@YES;
                stage=@"state-guards";
                Require([core resetWithError:&error]);
                Require(![core learnSelectionWithError:&error] && error.code==HaoGouCoreInputRejected);
                Require(![core appendInput:@"" error:&error] && error.code==HaoGouCoreInputRejected);
                Require([core appendInput:@"nihao" error:&error]);
                NSArray *snapshot=[core candidatesWithError:&error]; Require(snapshot.count>0);
                Require(![core selectCandidateAtIndex:snapshot.count error:&error] && error.code==HaoGouCoreCandidateOutOfRange);
                Require([[core candidatesWithError:&error] isEqual:snapshot]);
                Require([core resetWithError:&error] && [core appendInput:@"zhongguo" error:&error]);
                Require(![snapshot.firstObject isEqual:[core candidatesWithError:&error].firstObject]);
                report[@"bounds_and_state_guards"]=@YES;
                stage=@"configuration";
                Require([core inputConfigurationWithError:&error]!=nil && !error);
                dispatch_semaphore_t done=dispatch_semaphore_create(0);
                stage=@"thread-guard";
                __block BOOL rejected=NO;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                    NSError *wrongThread=nil;
                    rejected=[core candidatesWithError:&wrongThread]==nil && wrongThread.code==HaoGouCoreWrongThread;
                    dispatch_semaphore_signal(done);
                });
                Require(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC))==0 && rejected);
                report[@"background_thread_rejected"]=@YES;
                stage=@"learning";
                Require([core resetWithError:&error] && [core appendInput:@"nihao" error:&error]);
                NSUInteger prior=[[core candidatesWithError:&error] indexOfObject:@"倪浩"];
                Require(prior!=NSNotFound && prior>0);
                for (NSUInteger lesson=0;lesson<30;lesson++) {
                    Require([core resetWithError:&error] && [core appendInput:@"nihao" error:&error]);
                    NSUInteger index=[[core candidatesWithError:&error] indexOfObject:@"倪浩"];
                    Require(index!=NSNotFound && [[core selectCandidateAtIndex:index error:&error] isEqual:@"倪浩"]);
                    Require([core learnSelectionWithError:&error]);
                    Require(![core learnSelectionWithError:&error] && error.code==HaoGouCoreInputRejected);
                }
                Require([core saveLearningWithError:&error]);
                Require([core resetWithError:&error] && [core appendInput:@"nihao" error:&error]);
                Require([[core candidatesWithError:&error].firstObject isEqual:@"倪浩"]);
                report[@"learning_rank_before"]=@(prior);
                report[@"learning_rank_after"]=@0;
                report[@"learning_lessons"]=@30;
            }
            report[@"passed"]=@YES;
        } @catch(NSException *exception) {
            report[@"passed"]=@NO; report[@"exception_name"]=exception.name;
            report[@"failed_stage"]=stage;
        }
        report[@"personal_data_read"]=@NO;
        NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_CORE_REPORT")];
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
    });
}
