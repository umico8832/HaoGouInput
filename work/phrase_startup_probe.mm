#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalExists;
static BOOL ResourcesUnavailable;
static NSString *Resources;
static NSMutableDictionary *Results;
static id Controller,Advanced,Manager;

static id Object(id receiver,const char *name) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(name));
}
static id Field(id receiver,const char *name) {
    Ivar field=class_getInstanceVariable([receiver class],name);
    return field?object_getIvar(receiver,field):nil;
}
static void Require(BOOL ok,NSString *reason) {
    if (!ok) @throw [NSException exceptionWithName:@"PhraseStartupFailure" reason:reason userInfo:nil];
}
static void Report(void) {
    [[NSJSONSerialization dataWithJSONObject:Results options:NSJSONWritingPrettyPrinted error:nil]
        writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_PHRASE_REPORT")] atomically:YES];
}
static void Failure(NSException *exception) {
    Results[@"passed"]=@NO;
    Results[@"error"]=exception.reason ?: exception.name;
    Report();
}
static void NoEditorPresentation(id object,SEL selector,id sheet,id parent,id delegate,SEL completion,void *context) {}
static BOOL ResourceExists(id object,SEL selector,NSString *path) {
    return ResourcesUnavailable && [path isEqual:Resources]?NO:((BOOL(*)(id,SEL,id))OriginalExists)(object,selector,path);
}
static void FetchStatus(void (^completion)(NSDictionary *)) {
    NSString *source=[NSString stringWithUTF8String:getenv("HAOGOU_STATUS_SOURCE")];
    NSString *request=NSUUID.UUID.UUIDString;
    NSDistributedNotificationCenter *center=NSDistributedNotificationCenter.defaultCenter;
    __block id observer=nil;
    __block BOOL received=NO;
    observer=[center addObserverForName:[source stringByAppendingString:@".customPhraseStatus"]
        object:NSBundle.mainBundle.bundleIdentifier queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
        if (received || ![note.userInfo[@"request"] isEqual:request]) return;
        received=YES;
        [center removeObserver:observer];
        observer=nil;
        NSMutableDictionary *status=[note.userInfo mutableCopy];
        [status removeObjectForKey:@"request"];
        @try {completion(status);} @catch(NSException *exception) {Failure(exception);}
    }];
    [center postNotificationName:[source stringByAppendingString:@".requestCustomPhraseStatus"] object:nil
        userInfo:@{@"request":request,@"target":NSBundle.mainBundle.bundleIdentifier} deliverImmediately:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if (received) return;
        received=YES;
        [center removeObserver:observer];
        observer=nil;
        Failure([NSException exceptionWithName:@"PhraseStartupFailure" reason:@"read-only phrase status responds" userInfo:nil]);
    });
}
static BOOL Contains(NSString *code,NSString *text) {
    for (NSDictionary *row in Field(Manager,"m_abbrSetArrayAll"))
        if ([row[@"abbrPy"] isEqual:code] && [row[@"abbrPhrase"] isEqual:text]) return YES;
    return NO;
}
static BOOL Save(void) {
    ((void(*)(id,SEL))objc_msgSend)(Manager,sel_registerName("saveAbbrSetToFile"));
    return ((BOOL(*)(id,SEL))objc_msgSend)(Manager,sel_registerName("haogouPhraseSaveSucceeded"));
}
static NSMutableDictionary *Add(NSString *code,NSString *text) {
    NSMutableArray *rows=Field(Manager,"m_abbrSetArrayAll");
    Require([rows isKindOfClass:NSMutableArray.class],@"draft storage exists after a failed load");
    NSMutableDictionary *row=[@{@"abbrPy":code,@"abbrPhrase":text,@"pos":@"1",@"isCheck":@"1",@"type":@"add"} mutableCopy];
    [rows addObject:row];
    ((void(*)(id,SEL,id))objc_msgSend)(Manager,sel_registerName("addShowAbbrSetArray:"),row);
    return row;
}
static void ValidateCurrent(void) {
    BOOL found=Contains(@"vv",@"qa@example.invalid");
    Results[@"existing_phrase_visible"]=@(found);
    Results[@"save_succeeded"]=@(Save());
    FetchStatus(^(NSDictionary *status){
        Results[@"status"]=status;
        Require(found,@"existing vv phrase is visible before any explicit reload");
        Require([Results[@"save_succeeded"] boolValue],@"save works after a cold local open");
        Require([status[@"engine_ready"] boolValue],@"engine is ready after save");
        if (getenv("HAOGOU_PHRASE_STARTUP_PHASE") && strcmp(getenv("HAOGOU_PHRASE_STARTUP_PHASE"),"expect-numeric")==0) {
            Require(Contains(@"nv",@"12345678901234567890"),@"numeric phrase reappears in editor after restart");
            Results[@"numeric_phrase_visible_after_restart"]=@YES;
        }
        NSUInteger calls=[status[@"engine_init_calls"] unsignedIntegerValue];
        NSMutableDictionary *pending=Add(@"zxv",@"稍后保存验收");
        ((void(*)(id,SEL,id))objc_msgSend)(Advanced,sel_registerName("manageAbbrs:"),nil);
        ((BOOL(*)(id,SEL,id,BOOL))objc_msgSend)(NSApp.delegate,sel_registerName("applicationShouldHandleReopen:hasVisibleWindows:"),NSApp,NO);
        Require([Field(Manager,"m_abbrSetArrayAll") containsObject:pending],@"reopening editor preserves unsaved edits");
        FetchStatus(^(NSDictionary *reopened){
            Require([reopened[@"engine_init_calls"] unsignedIntegerValue]==calls,@"ready engine is not initialized again");
            Results[@"reopen_preserves_edits_without_reinitialization"]=@YES;
            Require(![(NSWindow *)Field(Manager,"m_win") isVisible] &&
                ![(NSWindow *)Object(Controller,"m_panel") isVisible] &&
                NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"phrase verification stays in background");
            Results[@"passed"]=@YES;
            Results[@"background_only"]=@YES;
            Results[@"editor_presentation_suppressed"]=@YES;
            Report();
        });
    });
}
static void CheckEditor(void) {
    @try {
        Controller=Object((id)NSClassFromString(@"SGOfflinePreferencesRuntime"),"currentController");
        Require(Controller!=nil,@"settings window opened through local request");
        Advanced=Object(Controller,"m_controllerAdvance");
        ((void(*)(id,SEL,id))objc_msgSend)(Advanced,sel_registerName("manageAbbrs:"),nil);
        Manager=Field(Advanced,"m_abbrManager");
        Require(Manager!=nil,@"native phrase editor exists");
        FetchStatus(^(NSDictionary *initial){
            Results[@"initial_status"]=initial;
            NSString *phase=[NSString stringWithUTF8String:getenv("HAOGOU_PHRASE_STARTUP_PHASE") ?: "cold-open"];
            if (![phase isEqual:@"init-retry"]) {ValidateCurrent();return;}
            NSString *root=[Object(Object((id)NSClassFromString(@"SGInputConfig"),"sharedInstance"),"preferencefilePath") stringByDeletingLastPathComponent];
            NSString *path=[root stringByAppendingPathComponent:@"sgim_phrases.bin"];
            NSData *before=[NSData dataWithContentsOfFile:path];
            Require(before.length>0,@"synthetic existing phrase file is present");
            Require(![initial[@"engine_ready"] boolValue],@"resource failure prevents initialization");
            NSMutableDictionary *draft=Add(@"nv",@"12345678901234567890");
            Require(!Save(),@"unavailable engine rejects save");
            FetchStatus(^(NSDictionary *failed){
                Require([failed[@"save_stage"] integerValue]==1 && ![failed[@"engine_ready"] boolValue],@"unavailable save reports P01");
                Require([before isEqual:[NSData dataWithContentsOfFile:path]] &&
                    [Field(Manager,"m_abbrSetArrayAll") containsObject:draft] && [draft[@"type"] isEqual:@"add"],@"failed save preserves original file and pending numeric phrase");
                Results[@"failure_status"]=failed;
                Results[@"failed_save_preserved_file_and_draft"]=@YES;
                ResourcesUnavailable=NO;
                Require(Save(),@"retry initializes engine and saves without reopening editor");
                Require(Contains(@"nv",@"12345678901234567890"),@"numeric draft survives recovery");
                Results[@"retry_preserved_numeric_phrase"]=@YES;
                ValidateCurrent();
            });
        });
    } @catch(NSException *exception) {Failure(exception);}
}
__attribute__((constructor)) static void VerifyPhraseStartup(void) {
    Results=[NSMutableDictionary dictionary];
    NSString *host=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    Resources=[host stringByAppendingPathComponent:@"Contents/Resources/SogouImeKernelResources.bundle/SogouInput"];
    ResourcesUnavailable=getenv("HAOGOU_PHRASE_STARTUP_PHASE") && strcmp(getenv("HAOGOU_PHRASE_STARTUP_PHASE"),"init-retry")==0;
    OriginalExists=method_setImplementation(class_getInstanceMethod(NSFileManager.class,@selector(fileExistsAtPath:)),(IMP)ResourceExists);
    method_setImplementation(class_getInstanceMethod(NSApplication.class,
        sel_registerName("beginSheet:modalForWindow:modalDelegate:didEndSelector:contextInfo:")),(IMP)NoEditorPresentation);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        @try {
            NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
            Require([identifier hasPrefix:@"dev.ht"] && [identifier hasSuffix:@".preferences"],@"isolated settings identity");
            NSString *prefix=[identifier substringToIndex:identifier.length-@".preferences".length];
            NSInteger tab=getenv("HAOGOU_PHRASE_INITIAL_TAB")?atoi(getenv("HAOGOU_PHRASE_INITIAL_TAB")):1;
            [[NSDistributedNotificationCenter defaultCenter] postNotificationName:[prefix stringByAppendingString:@".openLocalPreferences"]
                object:nil userInfo:@{@"tab":@(tab),@"target":identifier,@"request":NSUUID.UUID.UUIDString} deliverImmediately:YES];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{CheckEditor();});
        } @catch(NSException *exception) {Failure(exception);}
    });
}
