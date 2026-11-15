// 仅在 HT 后台会话执行：原生对象、持久化与新表格桥接的对照探针。
#import "settings_ui_bridge.h"
#import "preferences_runtime.h"
#import "settings_semantic_probe.h"
#import <objc/message.h>
#import <objc/runtime.h>

static id Field(id object,const char *name) {Ivar ivar=class_getInstanceVariable(object_getClass(object),name);return ivar?object_getIvar(object,ivar):nil;}
static id Object(id object,const char *name) {return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(name));}
static void Call(id object,const char *name) {((void(*)(id,SEL))objc_msgSend)(object,sel_registerName(name));}
static void Require(BOOL ok,NSString *message) {if (!ok) @throw [NSException exceptionWithName:@"SettingsTablesFailure" reason:message userInfo:nil];}
static NSArray *RuleKeys=@[@"apps.englishPunctuation",@"apps.hideInline",@"apps.autoEnglish"];
static id List(NSInteger column) {
    id owner=Field(HaoGouPrefsController(),column==2?"m_controllerAdvance":"_commonViewViewController");
    id list=Object(owner,"appWindowController");
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(list,sel_registerName("loadDataByType:"),column==0?3:column==1?2:0);
    return list;
}
static NSDictionary *Snapshot(void) {
    NSMutableDictionary *snapshot=[NSMutableDictionary dictionary];
    for (NSInteger column=0;column<3;column++) {
        id list=List(column);NSString *path=Field(list,"m_appsUserSetPath");
        snapshot[RuleKeys[column]]=[NSArray arrayWithContentsOfFile:path] ?: @[];
    }
    NSString *path=[HaoGouPrefsProfileRoot() stringByAppendingPathComponent:@"UserPreferences.plist"];
    snapshot[@"preferences"]=[NSDictionary dictionaryWithContentsOfFile:path] ?: @{};
    return snapshot;
}
static NSDictionary *Barrier(NSUInteger sequence) {
    NSDictionary *env=NSProcessInfo.processInfo.environment;
    NSString *token=[NSString stringWithFormat:@"%lu",(unsigned long)sequence];
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:env[@"HAOGOU_WRITE_BARRIER"] object:token userInfo:nil deliverImmediately:YES];
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];
    while (deadline.timeIntervalSinceNow>0) {
        NSData *data=[NSData dataWithContentsOfFile:env[@"HAOGOU_WRITE_ACK"]];
        NSDictionary *ack=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
        if ([ack[@"token"] isEqual:token]) return ack[@"notifications"];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.002]];
    }
    Require(NO,@"input process received rule notifications");return nil;
}
static NSMutableArray *Steps;
static void Record(NSString *name) {
    NSDictionary *received=Barrier(Steps.count+1);
    [Steps addObject:@{@"step":name,@"disk":Snapshot(),@"received":received}];
}
static IMP OriginalAlert,OriginalSave,OriginalPhraseWrite;
static BOOL FailSave;
static NSUInteger AlertCount,DefaultCalls[3];
static IMP DefaultImplementations[3];
static BOOL AcceptRestore;
static void Alert(id alert,SEL selector,NSWindow *parent,void (^completion)(NSModalResponse)) {
    Require([parent.identifier isEqual:@"HaoGouSettingsUI"],@"confirmation is attached to the new settings window");
    Require([alert buttons].count==2 && [(NSButton *)[alert buttons][0] hasDestructiveAction],@"confirmation has a destructive button and cancel");
    AlertCount++;
    BOOL deleting=[[alert messageText] hasPrefix:@"删除"];
    if (completion) completion((deleting?!getenv("HAOGOU_TABLE_CANCEL_DELETE"):AcceptRestore)?NSAlertFirstButtonReturn:NSAlertSecondButtonReturn);
}
static void Defaults(id self,SEL selector) {
    NSString *name=NSStringFromClass([self class]);
    NSUInteger index=[name isEqual:@"SGCommonViewController"]?0:[name isEqual:@"SGKeyPressSet"]?1:2;
    DefaultCalls[index]++;((void(*)(id,SEL))DefaultImplementations[index])(self,selector);
}
static BOOL WriteArray(id self,SEL selector,id path,BOOL atomic) {
    if (FailSave) return NO;
    return ((BOOL(*)(id,SEL,id,BOOL))OriginalSave)(self,selector,path,atomic);
}
static BOOL PhraseWrite(id self,SEL selector,id rows,id path) {
    if (getenv("HAOGOU_TABLE_BLOCK_PHRASE_SAVE")) return NO;
    return ((BOOL(*)(id,SEL,id,id))OriginalPhraseWrite)(self,selector,rows,path);
}
static void CheckNativeValidation(id<HaoGouSettingsBackend> backend) {
    id detail=[(id)objc_getClass("SGAbbrDetail") new];
    NSTextField *abbreviation=[NSTextField new],*abbreviationTip=[NSTextField new],*contentTip=[NSTextField new];
    NSTextView *content=[NSTextView new];NSPopUpButton *position=[NSPopUpButton new];[position addItemsWithTitles:@[@"1",@"2",@"3",@"4",@"5",@"6",@"7",@"8",@"9"]];
    for (NSArray *pair in @[@[@"setAbbrPy:",abbreviation],@[@"setAbbrContent:",content],@[@"setAbbrPos:",position],@[@"setTipsLabel:",abbreviationTip],@[@"setContentsTipsLabel:",contentTip]])
        ((void(*)(id,SEL,id))objc_msgSend)(detail,NSSelectorFromString(pair[0]),pair[1]);
    NSArray *cases=@[@[@"",@"内容"],@[@"a1",@"内容"],@[[@"a" stringByPaddingToLength:22 withString:@"a" startingAtIndex:0],@"内容"],
        @[@"letters",@""],@[@"letters",@" 开头"],@[@"letters",@"\n开头"],@[@"letters",@"\t开头"],@[@"letters",[@"字" stringByPaddingToLength:30001 withString:@"字" startingAtIndex:0]]];
    for (NSArray *pair in cases) {
        abbreviation.stringValue=pair[0];content.string=pair[1];abbreviationTip.stringValue=@"";contentTip.stringValue=@"";
        ((void(*)(id,SEL,id))objc_msgSend)(detail,sel_registerName("saveAbbr:"),nil);
        HaoGouPhraseRow *row=[HaoGouPhraseRow new];row.identifier=NSUUID.UUID.UUIDString;row.abbreviation=pair[0];row.phrase=pair[1];row.position=@"1";
        NSString *native=abbreviationTip.stringValue.length?abbreviationTip.stringValue:contentTip.stringValue;
        Require(native.length && [[backend validatePhrase:row] isEqual:native],[NSString stringWithFormat:@"native validation differs: %@ / %@",native,[backend validatePhrase:row]]);
    }
}
__attribute__((constructor)) static void VerifyTables(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[@{@"level":@"L1",@"personal_data_used":@NO} mutableCopy];
        @try {
            id<HaoGouSettingsBackend> backend=HaoGouSettingsBackendShared();[backend settingStates];
            BOOL bridge=[NSProcessInfo.processInfo.environment[@"HAOGOU_TABLE_MODE"] isEqual:@"bridge"];
            Steps=[NSMutableArray array];
            NSArray *phraseIdentifiers=[[backend phraseRows] valueForKey:@"identifier"];
            Require(![backend deletePhrases:phraseIdentifiers],@"reset synthetic phrases through native manager");
            Call(Field(Field(HaoGouPrefsController(),"m_controllerAdvance"),"m_abbrManager"),"saveAbbrSetToFile");
            for (NSInteger column=0;column<3;column++) {
                id list=List(column);
                NSString *directory=[Field(list,"m_appsUserSetPath") stringByDeletingLastPathComponent];
                NSString *isolatedRoot=[HaoGouPrefsProfileRoot() stringByDeletingLastPathComponent];
                Require([directory hasPrefix:[isolatedRoot stringByAppendingString:@"/"]],@"native application fixtures stay inside this HT session");
                Require([NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil],@"create synthetic native application storage");
                [Field(list,"m_appsUserSetArray") removeAllObjects];Call(list,"saveSetToPlist");
            }
            if (bridge) {
                // 从没用过名单窗口的数据目录里没有名单目录，原生保存不会自建，桥接要先补建。
                NSDictionary *preferencesBefore=Snapshot()[@"preferences"];
                NSControlStateValue allBefore=((NSButton *)Field(List(0),"m_enableInAllAppsBtn")).state;
                NSInteger toggleBefore=((HaoGouSettingState *)[backend settingStates][RuleKeys[0]]).value;
                NSString *directory=[Field(List(0),"m_appsUserSetPath") stringByDeletingLastPathComponent];
                Require([NSFileManager.defaultManager removeItemAtPath:directory error:nil],@"remove synthetic native list directory");
                Require(![backend setApplicationScope:2 column:0],@"scope before missing directory");
                [backend addApplicationURLs:@[[NSURL fileURLWithPath:@"/System/Applications/Notes.app"]]];
                Require(![backend setApplicationChecked:YES identifier:@"com.apple.Notes" column:0],@"bridge save recreates missing native list directory");
                Require([NSFileManager.defaultManager fileExistsAtPath:Field(List(0),"m_appsUserSetPath")],@"native list written after directory recreation");
                Require(![backend removeApplication:@"com.apple.Notes"],@"remove missing-directory fixture");
                [backend leaveApplicationsPage];
                id first=List(0);NSButton *all=Field(first,"m_enableInAllAppsBtn");all.state=allBefore;
                ((void(*)(id,SEL,id))objc_msgSend)(first,sel_registerName("setEnableInAllApps:"),all);
                [backend setSettingValue:toggleBefore forKey:RuleKeys[0]];
                NSDictionary *preferencesAfter=Snapshot()[@"preferences"];NSMutableArray *changed=[NSMutableArray array];
                for (NSString *key in [[NSSet setWithArray:preferencesBefore.allKeys] setByAddingObjectsFromArray:preferencesAfter.allKeys])
                    // 原生会把缺省的开关写成显式的 0，语义不变。
                    if (![preferencesBefore[key] isEqual:preferencesAfter[key]] && !(preferencesBefore[key]==nil && [preferencesAfter[key] respondsToSelector:@selector(integerValue)] && [preferencesAfter[key] integerValue]==0)) [changed addObject:[NSString stringWithFormat:@"%@:%@→%@",key,preferencesBefore[key],preferencesAfter[key]]];
                Require(!changed.count,[@"missing-directory case restores preferences: " stringByAppendingString:[changed componentsJoinedByString:@", "]]);
                // 同一目录里的其他名单也被删了；按初始方式重写，和原生对照组从同一状态开始。
                for (NSInteger column=0;column<3;column++) { id list=List(column);[Field(list,"m_appsUserSetArray") removeAllObjects];Call(list,"saveSetToPlist"); }
            }
            Barrier(0);
            NSArray *rules=[backend applicationRules];
            Require(rules.count==3 && [rules[0] supportsAll] && ![rules[1] supportsAll] && ![rules[2] supportsAll],@"only native English punctuation supports all apps");
            for (id rule in rules) Require([rule editable],@"all three native lists expose original save chain");
            NSString *identifier=@"invalid.example.HaoGouTableSynthetic";
            for (NSInteger column=0;column<3;column++) {
                for (NSNumber *scopeValue in column==0?@[@2,@1,@0,@2]:@[@2,@0,@2]) {
                    NSInteger scope=scopeValue.integerValue;
                    if (bridge) Require(![backend setApplicationScope:scope column:column],@"scope bridge saves");
                    else {
                        id list=List(column);
                        if (column==0) {
                            NSButton *button=Field(list,"m_enableInAllAppsBtn");button.state=scope==1?NSControlStateValueOn:NSControlStateValueOff;
                            ((void(*)(id,SEL,id))objc_msgSend)(list,sel_registerName("setEnableInAllApps:"),button);
                        }
                        [backend setSettingValue:scope==0?0:1 forKey:RuleKeys[column]];
                    }
                    Record([NSString stringWithFormat:@"scope-%ld-%ld",column,scope]);
                    Require([[backend applicationRules][column] scope]==scope,@"scope readback");
                }
                id list=List(column);NSMutableArray *array=Field(list,"m_appsUserSetArray");
                NSMutableDictionary *seed=[@{@"name":identifier,@"identifier":identifier,@"iconPath":@"",@"isCheck":@"1",@"from":@"user"} mutableCopy];
                [array addObject:seed];Call(list,"saveSetToPlist");
                Require([[NSArray arrayWithContentsOfFile:Field(list,"m_appsUserSetPath")] containsObject:seed],[NSString stringWithFormat:@"native seed persists at native save destination: %@ parent=%d",Field(list,"m_appsUserSetPath"),[NSFileManager.defaultManager fileExistsAtPath:[Field(list,"m_appsUserSetPath") stringByDeletingLastPathComponent]]]);
                list=List(column);Require([Field(list,"m_appsUserSetArray") containsObject:seed],@"native load reads back seed");
                Record([NSString stringWithFormat:@"seed-%ld",column]);
                for (NSNumber *value in @[@NO,@YES]) {
                    BOOL check=value.boolValue;
                    if (bridge) { NSString *error=[backend setApplicationChecked:check identifier:identifier column:column];
                        Require(!error,[NSString stringWithFormat:@"table cell %ld/%d saves: %@",column,check,error]); }
                    else {
                        list=List(column);array=Field(list,"m_appsUserSetArray");
                        NSIndexSet *matches=[array indexesOfObjectsPassingTest:^BOOL(id row,NSUInteger index,BOOL *stop){return [row[@"identifier"] isEqual:identifier];}];
                        NSTableView *table=Field(list,"m_appsTableView");
                        if (check) {
                            NSMutableDictionary *unchecked=[seed mutableCopy];unchecked[@"isCheck"]=@"0";[array addObject:unchecked];
                            NSTableColumn *checkbox=nil;for (NSTableColumn *column in table.tableColumns) if ([column.identifier isEqual:@"isCheck"]) checkbox=column;
                            Require(checkbox!=nil,@"native checkbox column exists");
                            ((void(*)(id,SEL,id,id,id,NSInteger))objc_msgSend)(list,sel_registerName("tableView:setObjectValue:forTableColumn:row:"),table,@YES,checkbox,array.count-1);
                        } else {
                            Require(matches.count==1,@"native fixture row is selected for removal");
                            [table reloadData];[table selectRowIndexes:[NSIndexSet indexSetWithIndex:matches.firstIndex] byExtendingSelection:NO];
                            Call(list,"deleteApp");
                        }
                    }
                    Record([NSString stringWithFormat:@"check-%ld-%d",column,check]);
                }
            }
            if (bridge) {
                Require(![backend removeApplication:identifier],@"remove row from all native arrays");
                [backend leaveApplicationsPage];
                for (HaoGouApplicationRow *row in [backend applicationRows]) Require(![row.identifier isEqual:identifier],@"removed row disappears");
            } else for (NSInteger column=0;column<3;column++) {
                id list=List(column);NSMutableArray *array=Field(list,"m_appsUserSetArray");
                NSIndexSet *matches=[array indexesOfObjectsPassingTest:^BOOL(id row,NSUInteger index,BOOL *stop){return [row[@"identifier"] isEqual:identifier];}];
                [array removeObjectsAtIndexes:matches];Call(list,"saveSetToPlist");
            }
            Record(@"remove-all");
            report[@"steps"]=Steps;
            if (bridge) {
                id list=List(0);NSMutableArray *array=Field(list,"m_appsUserSetArray");
                [array addObject:[@{@"name":identifier,@"identifier":identifier,@"iconPath":@"",@"isCheck":@"1",@"from":@"user"} mutableCopy]];Call(list,"saveSetToPlist");
                Method write=class_getInstanceMethod(object_getClass(array),@selector(writeToFile:atomically:));
                OriginalSave=method_setImplementation(write,(IMP)WriteArray);FailSave=YES;
                @try {Require([backend setApplicationChecked:NO identifier:identifier column:0]!=nil,@"list save failure is reported");}
                @finally {FailSave=NO;method_setImplementation(write,OriginalSave);}
                BOOL retained=NO;
                for (HaoGouApplicationRow *row in [backend applicationRows]) if ([row.identifier isEqual:identifier]) retained=[row.checks[0] boolValue];
                Require(retained,@"list failure rolls back the cell");
                Require(![backend removeApplication:identifier],@"remove failure fixture");
                report[@"list_failure_rollback"]=@YES;
                HaoGouPhraseRow *row=[HaoGouPhraseRow new];row.identifier=NSUUID.UUID.UUIDString;row.abbreviation=@"htphrase";row.phrase=@"合成短语";row.position=@"1";
                Require(![backend savePhrase:row],@"phrase add saves through native manager");
                row.phrase=@"合成编辑";row.position=@"9";Require(![backend savePhrase:row],@"phrase edit saves");
                for (NSString *bad in @[@"",@"a1",[@"a" stringByPaddingToLength:22 withString:@"a" startingAtIndex:0]]) {
                    row.abbreviation=bad;Require([backend validatePhrase:row]!=nil && [backend savePhrase:row]!=nil,@"invalid abbreviation is rejected");
                }
                row.abbreviation=@"htphrase";
                for (NSString *bad in @[@"",@" 开头",@"\n开头",@"\t开头",[@"字" stringByPaddingToLength:30001 withString:@"字" startingAtIndex:0]]) {
                    row.phrase=bad;Require([backend validatePhrase:row]!=nil,@"native content bounds enforced");
                }
                row.phrase=@"保留保存失败内容";
                id manager=Field(Field(HaoGouPrefsController(),"m_controllerAdvance"),"m_abbrManager");
                NSString *path=Field(manager,"m_abbrSetPath"),*backup=[path stringByAppendingString:@".table-test"];
                NSFileManager *files=NSFileManager.defaultManager;
                Require([files moveItemAtPath:path toPath:backup error:nil],@"preserve synthetic phrase file");
                @try {
                    Require([files createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:nil],@"block synthetic destination");
                    Require([backend savePhrase:row]!=nil,@"phrase save failure reaches table");
                    Require([backend deletePhrases:@[row.identifier]]!=nil,@"delete failure reaches table");
                    BOOL found=NO;for (HaoGouPhraseRow *item in [backend phraseRows]) if ([item.identifier isEqual:row.identifier]) found=[item.phrase isEqual:row.phrase];
                    Require(found,@"failed edit and deletion retain pending content");
                } @finally {
                    [files removeItemAtPath:path error:nil];Require([files moveItemAtPath:backup toPath:path error:nil],@"restore synthetic destination");
                }
                Require(![backend savePhrase:row],@"retry preserves row identity");
                Require(![backend deletePhrases:@[row.identifier]],@"phrase delete saves");
                CheckNativeValidation(backend);
                report[@"phrase_add_edit_delete_validation_failure_retention"]=@YES;
                report[@"validation_compared_to_native_editor"]=@YES;
                Method phraseWrite=class_getClassMethod(objc_getClass("SGAbbrSync"),sel_registerName("writeAbbrFromArray:toPath:"));
                OriginalPhraseWrite=method_setImplementation(phraseWrite,(IMP)PhraseWrite);
                Method alert=class_getInstanceMethod(NSAlert.class,@selector(beginSheetModalForWindow:completionHandler:));
                OriginalAlert=method_setImplementation(alert,(IMP)Alert);
                [backend restoreAllDefaults];Require(AlertCount==1,@"one restore sheet, no native triple confirmation");
                NSArray *defaultClasses=@[@"SGCommonViewController",@"SGKeyPressSet",@"SGAdvanceSet"];
                for (NSUInteger index=0;index<3;index++) DefaultImplementations[index]=method_setImplementation(class_getInstanceMethod(NSClassFromString(defaultClasses[index]),sel_registerName("setDefaultValues")),(IMP)Defaults);
                AcceptRestore=YES;
                @try {
                    [backend restoreAllDefaults];
                    Require(AlertCount==2 && DefaultCalls[0]==1 && DefaultCalls[1]==1 && DefaultCalls[2]==1,@"one confirmation invokes all three original default-save methods");
                } @finally {
                    AcceptRestore=NO;
                    for (NSUInteger index=0;index<3;index++) method_setImplementation(class_getInstanceMethod(NSClassFromString(defaultClasses[index]),sel_registerName("setDefaultValues")),DefaultImplementations[index]);
                }
                report[@"restore_sheet_parent_and_native_defaults"]=@YES;
            }
            for (NSWindow *window in NSApp.windows) Require(!window.isVisible,@"background windows remain hidden");
            Require(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"background test never takes focus");
            report[@"passed"]=@YES;
        } @catch(NSException *exception) {report[@"passed"]=@NO;report[@"error"]=exception.reason ?: exception.name;report[@"steps"]=Steps ?: @[];}
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:NSProcessInfo.processInfo.environment[@"HAOGOU_TABLE_REPORT"] atomically:YES];
        if ([report[@"passed"] boolValue]) RunSemanticSettingsProbe("tables");
        else if (getenv("HAOGOU_SEMANTIC_REPORT"))
            [[NSJSONSerialization dataWithJSONObject:@{@"passed":@NO,@"failure":@"native table prerequisite failed"} options:0 error:nil] writeToFile:NSProcessInfo.processInfo.environment[@"HAOGOU_SEMANTIC_REPORT"] atomically:YES];
    });
}
