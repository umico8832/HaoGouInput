#import <AppKit/AppKit.h>
#import "settings_ui_bridge.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <initializer_list>

static id Object(id object,const char *name) {return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(name));}
static id Field(id object,const char *name) {Ivar field=class_getInstanceVariable([object class],name);return field?object_getIvar(object,field):nil;}
static void Require(BOOL ok,NSString *reason) {if (!ok) @throw [NSException exceptionWithName:@"PhraseVerificationFailed" reason:reason userInfo:nil];}
static IMP OriginalPost,OriginalChange;
static NSUInteger ScopedPosts,BlockedSharedPosts,ChangeCalls;
static void Post(id object,SEL selector,NSString *name,id sender,id info,BOOL immediate) {
    if ([name isEqual:@"kSogouNotifiyToSogouInputAbbrChange"]) {BlockedSharedPosts++;return;}
    NSString *expected=[NSString stringWithUTF8String:getenv("HAOGOU_PHRASE_NOTIFICATION")];
    if ([name isEqual:expected]) ScopedPosts++;
    ((void(*)(id,SEL,id,id,id,BOOL))OriginalPost)(object,selector,name,sender,info,immediate);
}
static void Change(id object,SEL selector,id note) {ChangeCalls++;((void(*)(id,SEL,id))OriginalChange)(object,selector,note);}
static NSArray *Candidates(NSString *input) {
    id py=Object(Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine"),"pyEngine");
    for (const char *name:{"clearInput","reset"}) ((void(*)(id,SEL))objc_msgSend)(py,sel_registerName(name));
    for (NSUInteger i=0;i<input.length;i++) {
        ((BOOL(*)(id,SEL,id))objc_msgSend)(py,sel_registerName("addInput:"),[input substringWithRange:NSMakeRange(i,1)]);
        ((void(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("convertWithHint:"),0);
        ((void(*)(id,SEL))objc_msgSend)(py,sel_registerName("updateComposingText"));
    }
    return [Object(py,"candidates") copy] ?: @[];
}
static void Report(NSDictionary *values) {
    [[NSJSONSerialization dataWithJSONObject:values options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_PHRASE_REPORT")] atomically:YES];
}
static void Save(id manager) {
    ((void(*)(id,SEL))objc_msgSend)(manager,sel_registerName("saveAbbrSetToFile"));
    Require(((BOOL(*)(id,SEL))objc_msgSend)(manager,sel_registerName("haogouPhraseSaveSucceeded")),@"native phrase write succeeded");
}
static id<HaoGouSettingsBackend> TableBackend(void) {
    return Object((id)objc_getClass("HaoGouSettingsBridgeBackend"),"shared");
}
static HaoGouPhraseRow *TableRow(NSDictionary *native) {
    id<HaoGouSettingsBackend> backend=TableBackend();
    for (HaoGouPhraseRow *row in [backend phraseRows]) if ([row.abbreviation isEqual:native[@"abbrPy"]]) {
        row.phrase=native[@"abbrPhrase"];row.position=native[@"pos"];return row;
    }
    return nil;
}
__attribute__((constructor)) static void VerifyPhrases(void) {
    Method post=class_getInstanceMethod(NSDistributedNotificationCenter.class,@selector(postNotificationName:object:userInfo:deliverImmediately:));
    OriginalPost=method_setImplementation(post,(IMP)Post);
    Method change=class_getInstanceMethod(objc_getClass("SGNotificationListenerManager"),sel_registerName("changeAbbr:"));
    if (change) OriginalChange=method_setImplementation(change,(IMP)Change);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        @try {
            NSString *phase=[NSString stringWithUTF8String:getenv("HAOGOU_PHRASE_PHASE")];
            if ([phase isEqual:@"watch"]) {
                Require(![Candidates(@"vv") containsObject:@"qa@example.invalid"],@"clean profile starts without custom phrase");
                NSString *ready=[[NSString stringWithUTF8String:getenv("HAOGOU_PHRASE_REPORT")] stringByAppendingString:@".ready"];
                [@"ready" writeToFile:ready atomically:YES encoding:NSUTF8StringEncoding error:nil];
                __block NSUInteger attempts=0;
                [NSTimer scheduledTimerWithTimeInterval:.1 repeats:YES block:^(NSTimer *timer){
                    BOOL found=[[Candidates(@"vv") firstObject] isEqual:@"qa@example.invalid"];
                    if (found || ++attempts>150) {
                        [timer invalidate];
                        id py=Object(Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine"),"pyEngine");
                        BOOL committed=found && ((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("selectCandidateAtIndex:"),0) && [Object(py,"committedText") isEqual:@"qa@example.invalid"];
                        Report(@{@"passed":@(found && ChangeCalls>0 && committed),@"live_update_received":@(ChangeCalls>0),@"first_candidate_matches":@(found),@"native_commit_matches":@(committed)});
                    }
                }];
                return;
            }
            if ([phase isEqual:@"read-table-seed"]) {
                Require([[Candidates(@"vv") firstObject] isEqual:@"qa@example.invalid"],@"table vv seed persists");
                NSArray *nal=Candidates(@"nal");
                Require([nal containsObject:@"好狗位置验收"],[NSString stringWithFormat:@"table nal seed persists: %@",nal]);
                Report(@{@"passed":@YES,@"table_seed_candidates":@YES});return;
            }
            if ([phase isEqual:@"read-startup-numeric"]) {
                Require([[Candidates(@"vv") firstObject] isEqual:@"qa@example.invalid"],@"existing phrase survives recovery");
                NSString *expected=@"12345678901234567890",*display=Candidates(@"nv").firstObject;
                BOOL abbreviated=[display hasSuffix:@"…"] && display.length>1 &&
                    [expected hasPrefix:[display substringToIndex:display.length-1]];
                Require([display isEqual:expected] || abbreviated,@"recovered numeric phrase is displayed as the first candidate");
                id py=Object(Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine"),"pyEngine");
                Require(((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("selectCandidateAtIndex:"),0) &&
                    [Object(py,"committedText") isEqual:expected],@"numeric phrase commits its complete original text");
                Require([Candidates(@"nal") containsObject:@"好狗位置验收"],@"other existing phrase survives recovery");
                Report(@{@"passed":@YES,@"existing_phrase_retained":@YES,@"numeric_first_candidate":@YES,
                    @"numeric_native_commit_matches":@YES,@"candidate_display_abbreviated":@(abbreviated),@"other_phrase_retained":@YES});
                return;
            }
            if ([phase hasPrefix:@"read-"]) {
                NSArray *vv=Candidates(@"vv"),*nal=Candidates(@"nal");
                BOOL present=[@[@"read-enabled",@"read-retried",@"read-reenabled"] containsObject:phase];
                NSString *expected=[phase isEqual:@"read-enabled"]?@"好狗短语已更新":@"好狗失败重试验收";
                Require(present?[[vv firstObject] isEqual:expected]:(![vv containsObject:@"好狗短语已更新"] && ![vv containsObject:@"好狗失败重试验收"]),@"enabled, disabled and deleted phrase behavior");
                Require([nal containsObject:@"好狗位置验收"],@"other phrase retained");
                Require([Candidates(@"nihao") containsObject:@"你好"],@"ordinary pinyin remains usable");
                Report(@{@"passed":@YES,@"phase":phase,@"first_candidate_matches":@(present),@"other_phrase_retained":@YES,@"ordinary_input_passed":@YES});
                return;
            }
            BOOL table=[NSProcessInfo.processInfo.environment[@"HAOGOU_PHRASE_TABLE"] isEqual:@"1"];
            id controller=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
            id advanced=Object(controller,"m_controllerAdvance"),manager=Field(advanced,"m_abbrManager");
            Require(manager!=nil,@"native phrase manager exists");
            ((void(*)(id,SEL,BOOL))objc_msgSend)(manager,sel_registerName("loadData:"),NO);
            id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
            NSString *root=[Object(config,"preferencefilePath") stringByDeletingLastPathComponent];
            NSString *path=Field(manager,"m_abbrSetPath");
            Require([path isEqual:[root stringByAppendingPathComponent:@"sgim_phrases.bin"]],@"editor and engine use the same profile");
            NSMutableArray *rows=Field(manager,"m_abbrSetArrayAll");
            if ([phase isEqual:@"write"]) {
                NSButton *toggle=Field(advanced,"m_useAbbrBtn");toggle.state=NSControlStateValueOn;
                ((void(*)(id,SEL,id))objc_msgSend)(advanced,sel_registerName("setUseAbbr:"),toggle);
                Require([((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),@"keyEnableUserPhrase") boolValue],@"native master switch enabled");
                for (NSArray *pair in @[@[@"vv",@"qa@example.invalid"],@[@"nal",@"好狗位置验收"]]) {
                    if (table) {
                        HaoGouPhraseRow *row=[(id)objc_getClass("HaoGouPhraseRow") new];row.identifier=NSUUID.UUID.UUIDString;
                        row.abbreviation=pair[0];row.phrase=pair[1];row.position=@"1";
                        Require(![TableBackend() savePhrase:row],@"table phrase add uses native save");
                    } else [rows addObject:[@{@"abbrPy":pair[0],@"abbrPhrase":pair[1],@"pos":@"1",@"isCheck":@"1",@"type":@"add"} mutableCopy]];
                }
                if (!table) Save(manager);
            } else {
                NSMutableDictionary *row=nil;
                for (NSMutableDictionary *item in rows) if ([item[@"abbrPy"] isEqual:@"vv"]) {row=item;break;}
                Require(row!=nil,@"phrase survived preference process restart");
                row[@"type"]=[phase isEqual:@"delete"]?@"del":@"edit";
                if ([phase isEqual:@"edit"]) row[@"abbrPhrase"]=@"好狗短语已更新";
                if ([phase isEqual:@"disable"]) row[@"isCheck"]=@"0";
                if ([phase isEqual:@"enable"]) row[@"isCheck"]=@"1";
                if ([phase isEqual:@"failure"]) {
                    row[@"abbrPhrase"]=@"好狗失败重试验收";
                    NSFileManager *files=NSFileManager.defaultManager;NSError *error=nil;
                    NSString *backup=[path stringByAppendingString:@".failure-backup"];
                    Require([files moveItemAtPath:path toPath:backup error:&error],@"preserve test phrase file");
                    @try {
                        Require([files createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&error],@"block phrase destination");
                        if (table) Require([TableBackend() savePhrase:TableRow(row)]!=nil,@"table save failure is reported");
                        else ((void(*)(id,SEL))objc_msgSend)(manager,sel_registerName("saveAbbrSetToFile"));
                        Require(!((BOOL(*)(id,SEL))objc_msgSend)(manager,sel_registerName("haogouPhraseSaveSucceeded")),@"save failure reported");
                        Require([row[@"type"] isEqual:@"edit"] && [row[@"abbrPhrase"] isEqual:@"好狗失败重试验收"] && [rows containsObject:row],@"failed write preserves pending edit");
                    } @finally {
                        [files removeItemAtPath:path error:nil];
                        Require([files moveItemAtPath:backup toPath:path error:&error],@"restore test phrase file");
                    }
                }
                if (table && [phase isEqual:@"delete"]) {
                    // 删除标记由表格接口设置，保留这里的原生行供旧路径对照。
                    row[@"type"]=@"edit";
                    Require(![TableBackend() deletePhrases:@[TableRow(row).identifier]],@"table deletion saves");
                } else if (table && ![@[@"disable",@"enable"] containsObject:phase]) Require(![TableBackend() savePhrase:TableRow(row)],@"table edit or retry saves");
                else Save(manager);
            }
            Require([NSFileManager.defaultManager fileExistsAtPath:path],@"phrase file persisted");
            Require(ScopedPosts>0 && BlockedSharedPosts==0,@"phrase notifications use the isolated source");
            Report(@{@"passed":@YES,@"phase":phase,@"profile_path_matches":@YES,@"file_persisted":@YES,@"scoped_posts":@(ScopedPosts),@"unscoped_posts":@(BlockedSharedPosts)});
        } @catch(NSException *exception) {Report(@{@"passed":@NO,@"error":exception.reason ?: exception.name});}
    });
}
