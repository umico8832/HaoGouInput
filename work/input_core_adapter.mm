#import "input_core_adapter.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import "local_settings.h"
#include <dlfcn.h>

NSString *const HaoGouCoreErrorDomain=@"dev.haogou.core";

static BOOL Fail(NSError **error,HaoGouCoreError code,NSString *description) {
    if (error) *error=[NSError errorWithDomain:HaoGouCoreErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey:description}];
    return NO;
}
static BOOL MainThread(NSError **error) {
    if (error) *error=nil;
    return NSThread.isMainThread || Fail(error,HaoGouCoreWrongThread,@"Input core operations require the main thread.");
}
static BOOL CheckABI(Class cls,BOOL classMethod,const char *selector,const char *encoding,NSError **error) {
    if (!cls) return Fail(error,HaoGouCoreUnavailable,@"The native input runtime is unavailable in this process.");
    Method method=classMethod?class_getClassMethod(cls,sel_registerName(selector)):class_getInstanceMethod(cls,sel_registerName(selector));
    if (!method || strcmp(method_getTypeEncoding(method),encoding)!=0)
        return Fail(error,HaoGouCoreIncompatibleABI,@"The native input runtime does not match the supported interface.");
    return YES;
}
static id Object(id receiver,const char *selector) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector));
}
static void Action(id receiver,const char *selector) {
    ((void(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector));
}

@interface HaoGouInputCore ()
@property(strong) id nativeEngine;
@property(strong) id nativeConfig;
@property BOOL selectionAvailable;
- (instancetype)initWithEngine:(id)engine configuration:(id)configuration;
@end

@implementation HaoGouInputCore
+ (instancetype)attachWithError:(NSError **)error {
    if (!MainThread(error)) return nil;
    NSBundle *bundle=NSBundle.mainBundle;
    NSString *identifier=bundle.bundleIdentifier ?: @"";
    BOOL supportedIdentity=[identifier isEqualToString:@"dev.haogou.inputmethod"] ||
        [identifier isEqualToString:@"dev.sgoff.inputmethod.sogou"] ||
        [identifier rangeOfString:@"^dev\\.ht[0-9]{3}t\\.inputmethod$" options:NSRegularExpressionSearch].location!=NSNotFound;
    NSString *base=bundle.infoDictionary[@"CFBundleShortVersionString"];
    if (!supportedIdentity || ![bundle.infoDictionary[@"HaoGouProjectVersion"] isKindOfClass:NSString.class] ||
        ![bundle.infoDictionary[@"CFBundleVersion"] isEqual:@"11973"] ||
        ![@[@"6.25.1",@"6.25.1.11973"] containsObject:base ?: @""]) {
        Fail(error,HaoGouCoreUnavailable,@"The adapter requires a HaoGou host with the supported native engine baseline.");
        return nil;
    }
    Class conversion=objc_getClass("ConversionEngine"),py=objc_getClass("SGPyConversionEngine"),config=objc_getClass("SGInputConfig");
    if (!CheckABI(conversion,YES,"sharedConversionEngine","@16@0:8",error) ||
        !CheckABI(conversion,NO,"pyEngine","@16@0:8",error) ||
        !CheckABI(config,YES,"sharedInstance","@16@0:8",error) ||
        !CheckABI(config,NO,"objectForKey:","@24@0:8@16",error)) return nil;
    const struct { const char *selector; const char *encoding; } methods[]={
        {"clearInput","v16@0:8"},{"reset","v16@0:8"},{"addInput:","B24@0:8@16"},
        {"convertWithHint:","v24@0:8Q16"},{"updateComposingText","v16@0:8"},
        {"candidates","@16@0:8"},{"selectCandidateAtIndex:","B24@0:8Q16"},
        {"committedText","@16@0:8"},{"learnWord","v16@0:8"},
        {"learnWordDelaySubmit","v16@0:8"},{"syncSaveUsrDict","v16@0:8"},
        {"deleteBackward","v16@0:8"},
    };
    for (auto method:methods) if (!CheckABI(py,NO,method.selector,method.encoding,error)) return nil;
    id engine=Object(Object((id)conversion,"sharedConversionEngine"),"pyEngine");
    id configuration=Object((id)config,"sharedInstance");
    if (![engine isKindOfClass:py] || ![configuration isKindOfClass:config]) {
        Fail(error,HaoGouCoreUnavailable,@"The native input runtime has not finished initialization.");
        return nil;
    }
    static __weak HaoGouInputCore *attached;
    HaoGouInputCore *core=attached;
    if (!core) { core=[[self alloc] initWithEngine:engine configuration:configuration]; attached=core; }
    return core;
}
- (instancetype)initWithEngine:(id)engine configuration:(id)configuration {
    self=[super init];
    if (self) { self.nativeEngine=engine; self.nativeConfig=configuration; }
    return self;
}
- (BOOL)resetWithError:(NSError **)error {
    if (!MainThread(error)) return NO;
    self.selectionAvailable=NO;
    Action(self.nativeEngine,"clearInput");
    Action(self.nativeEngine,"reset");
    return YES;
}
- (BOOL)appendInput:(NSString *)input error:(NSError **)error {
    if (!MainThread(error)) return NO;
    if (![input isKindOfClass:NSString.class] || !input.length)
        return Fail(error,HaoGouCoreInputRejected,@"Input must be a nonempty string.");
    self.selectionAvailable=NO;
    BOOL allAccepted=YES;
    for (NSUInteger i=0;i<input.length;i++) {
        BOOL accepted=((BOOL(*)(id,SEL,id))objc_msgSend)(self.nativeEngine,sel_registerName("addInput:"),[input substringWithRange:NSMakeRange(i,1)]);
        ((void(*)(id,SEL,NSUInteger))objc_msgSend)(self.nativeEngine,sel_registerName("convertWithHint:"),0);
        Action(self.nativeEngine,"updateComposingText");
        allAccepted &= accepted;
    }
    if (!allAccepted) return Fail(error,HaoGouCoreInputRejected,@"The native engine rejected one or more characters; all characters were processed without rolling back the session.");
    return YES;
}
- (NSArray<NSString *> *)candidatesWithError:(NSError **)error {
    if (!MainThread(error)) return nil;
    id candidates=Object(self.nativeEngine,"candidates");
    if (!candidates) return @[];
    if (![candidates isKindOfClass:NSArray.class]) {
        Fail(error,HaoGouCoreInvalidResult,@"The native engine returned an unexpected candidate list.");
        return nil;
    }
    NSMutableArray *snapshot=[NSMutableArray array];
    for (id value in candidates) {
        if (![value isKindOfClass:NSString.class]) {
            Fail(error,HaoGouCoreInvalidResult,@"The native engine returned an unsupported candidate type.");
            return nil;
        }
        [snapshot addObject:[value copy]];
    }
    return [snapshot copy];
}
- (BOOL)deleteBackwardWithError:(NSError **)error {
    if (!MainThread(error)) return NO;
    self.selectionAvailable=NO;
    Action(self.nativeEngine,"deleteBackward");
    ((void(*)(id,SEL,NSUInteger))objc_msgSend)(self.nativeEngine,sel_registerName("convertWithHint:"),0);
    Action(self.nativeEngine,"updateComposingText");
    return YES;
}
- (BOOL)applyLocalSettings:(NSDictionary<NSString *,NSString *> *)changes error:(NSError **)error {
    return HaoGouApplyLocalSettings(changes,error);
}
- (NSString *)selectCandidateAtIndex:(NSUInteger)index error:(NSError **)error {
    NSArray *candidates=[self candidatesWithError:error];
    if (!candidates) return nil;
    // With no Chinese candidates, index zero is the native literal-input commit.
    if (index>=candidates.count && !(index==0 && candidates.count==0)) {
        Fail(error,HaoGouCoreCandidateOutOfRange,@"The requested candidate is outside the current list.");
        return nil;
    }
    self.selectionAvailable=NO;
    if (!((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(self.nativeEngine,sel_registerName("selectCandidateAtIndex:"),index)) {
        Fail(error,HaoGouCoreCommitNotReady,@"The native engine has not requested a commit. Composition may have advanced; query candidates or continue input.");
        return nil;
    }
    id committed=Object(self.nativeEngine,"committedText");
    if (!committed) committed=@"";
    if (![committed isKindOfClass:NSString.class]) {
        Fail(error,HaoGouCoreInvalidResult,@"The native engine returned an unexpected committed value.");
        return nil;
    }
    self.selectionAvailable=YES;
    return [committed copy];
}
- (BOOL)learnSelectionWithError:(NSError **)error {
    if (!MainThread(error)) return NO;
    if (!self.selectionAvailable) return Fail(error,HaoGouCoreInputRejected,@"Select a candidate before learning it.");
    Action(self.nativeEngine,"learnWord");
    Action(self.nativeEngine,"learnWordDelaySubmit");
    self.selectionAvailable=NO;
    return YES;
}
- (BOOL)saveLearningWithError:(NSError **)error {
    if (!MainThread(error)) return NO;
    auto begin=reinterpret_cast<void(*)()>(dlsym(RTLD_DEFAULT,"HaoGouSaveGuardBegin"));
    auto failure=reinterpret_cast<int(*)()>(dlsym(RTLD_DEFAULT,"HaoGouSaveGuardTakeFailure"));
    if (!begin || !failure) return Fail(error,HaoGouCoreUnavailable,@"The native persistence guard is unavailable.");
    begin();
    Action(self.nativeEngine,"syncSaveUsrDict");
    int code=failure();
    if (code) {
        if (error) *error=[NSError errorWithDomain:HaoGouCoreErrorDomain code:HaoGouCorePersistenceFailed userInfo:@{
            NSLocalizedDescriptionKey:@"A protected local dictionary replacement failed. The save can be retried.",
            NSUnderlyingErrorKey:[NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil]}];
        return NO;
    }
    return YES;
}
- (NSDictionary<NSString *,NSString *> *)inputConfigurationWithError:(NSError **)error {
    if (!MainThread(error)) return nil;
    NSMutableDictionary *values=[NSMutableDictionary dictionary];
    for (NSString *key in @[@"keyDefaultCnEn",@"keyDefaultJianFan",@"keyDefaultShape"]) {
        id value=((id(*)(id,SEL,id))objc_msgSend)(self.nativeConfig,sel_registerName("objectForKey:"),key);
        if ([value isKindOfClass:NSString.class]) values[key]=[value copy];
        else if ([value isKindOfClass:NSNumber.class]) values[key]=[value stringValue];
        else if (value) { Fail(error,HaoGouCoreInvalidResult,@"The native engine returned an unexpected configuration value."); return nil; }
    }
    return [values copy];
}
@end
