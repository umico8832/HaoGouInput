#import "settings_ui_bridge.h"
#import "preferences_runtime.h"
#import <objc/message.h>
#import <objc/runtime.h>

static NSMutableArray *Posts,*Actions,*Opened;
static BOOL Recording;
static NSUInteger PostDepth,ActionDepth;
static IMP Post2,Post3,Post4,PostOptions;
static NSMutableDictionary<NSString *,NSValue *> *OriginalActions;
static NSSet<NSString *> *ReplayLayoutTitles;
static NSSet<NSString *> *ReplayEnabledLayouts(id,SEL) { return ReplayLayoutTitles; }
static id Field(id owner,NSString *name) {
    Ivar ivar=owner?class_getInstanceVariable(object_getClass(owner),name.UTF8String):nullptr;
    return ivar?object_getIvar(owner,ivar):nil;
}
static id Owner(NSDictionary *entry) {
    return Field(HaoGouPrefsController(),@{@"Common":@"_commonViewViewController",@"KeyPress":@"m_controllerKeyPress",@"Advance":@"m_controllerAdvance"}[entry[@"owner"]]);
}
static NSControl *Control(NSDictionary *entry) { return Field(Owner(entry),entry[@"ivar"]); }
static void Require(BOOL ok,NSString *reason) {
    if (!ok) @throw [NSException exceptionWithName:@"SettingsWriteFailure" reason:reason userInfo:nil];
}
static id JSONValue(id value) {
    if (!value) return NSNull.null;
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *result=[NSMutableDictionary dictionary];
        for (id key in value) result[key]=JSONValue(value[key]);
        return result;
    }
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *result=[NSMutableArray array];
        for (id child in value) [result addObject:JSONValue(child)];
        return result;
    }
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) return value;
    if ([value isKindOfClass:NSData.class]) return [value base64EncodedStringWithOptions:0];
    return [value description];
}
static void CapturePost(NSString *name,id object,id info,NSUInteger options) {
    if (Recording && PostDepth==0) [Posts addObject:@{@"name":name ?: @"",@"object":JSONValue(object),@"userInfo":JSONValue(info),@"options":@(options)}];
}
static void P2(id self,SEL sel,NSString *name,id object) {
    CapturePost(name,object,nil,0);PostDepth++;
    @try { ((void(*)(id,SEL,id,id))Post2)(self,sel,name,object); } @finally { PostDepth--; }
}
static void P3(id self,SEL sel,NSString *name,id object,id info) {
    CapturePost(name,object,info,0);PostDepth++;
    @try { ((void(*)(id,SEL,id,id,id))Post3)(self,sel,name,object,info); } @finally { PostDepth--; }
}
static void P4(id self,SEL sel,NSString *name,id object,id info,BOOL immediately) {
    CapturePost(name,object,info,immediately?NSNotificationDeliverImmediately:0);PostDepth++;
    @try { ((void(*)(id,SEL,id,id,id,BOOL))Post4)(self,sel,name,object,info,immediately); } @finally { PostDepth--; }
}
static void PO(id self,SEL sel,NSString *name,id object,id info,NSUInteger options) {
    CapturePost(name,object,info,options);PostDepth++;
    @try { ((void(*)(id,SEL,id,id,id,NSUInteger))PostOptions)(self,sel,name,object,info,options); } @finally { PostDepth--; }
}
static NSString *ActionID(Class cls,SEL action) { return [NSString stringWithFormat:@"%@/%@",NSStringFromClass(cls),NSStringFromSelector(action)]; }
static void NativeAction(id target,SEL action,id sender) {
    if (Recording && ActionDepth==0) {
        NSMutableDictionary *row=[@{@"action":NSStringFromSelector(action) ?: @"",@"target":target?NSStringFromClass([target class]):@"responder",@"sender":sender?NSStringFromClass([sender class]):@"nil"} mutableCopy];
        if ([sender respondsToSelector:@selector(tag)]) row[@"tag"]=@([sender tag]);
        if ([sender isKindOfClass:NSView.class]) {
            NSMutableArray *ancestors=[NSMutableArray array];
            for (NSView *view=[sender superview];view;view=view.superview) [ancestors addObject:NSStringFromClass(view.class)];
            row[@"ancestors"]=ancestors;
        }
        [Actions addObject:row];
    }
    ActionDepth++;
    @try { ((void(*)(id,SEL,id))[OriginalActions[ActionID([target class],action)] pointerValue])(target,action,sender); } @finally { ActionDepth--; }
}
static void TraceAction(id target,SEL action) {
    if (!target || !action || [NSStringFromClass([target class]) hasPrefix:@"NS"]) return;
    NSString *key=ActionID([target class],action);
    if (OriginalActions[key]) return;
    Method method=class_getInstanceMethod([target class],action);
    Require(method && method_getNumberOfArguments(method)==3,@"native action ABI");
    OriginalActions[key]=[NSValue valueWithPointer:(const void *)method_setImplementation(method,(IMP)NativeAction)];
}
static void Opening(id window,SEL sel,id sender) {
    if (Recording) [Opened addObject:@{@"class":NSStringFromClass([window class]),@"title":[window title] ?: @"",@"content":NSStringFromClass([[window contentView] class]) ?: @"",@"request":NSStringFromSelector(sel)}];
}
static void Sheet(id self,SEL sel,NSWindow *sheet,NSWindow *parent,id delegate,SEL end,void *context) {
    Require(sheet!=nil && parent!=nil,@"native sheet and its parent exist");
    BOOL bridge=[NSProcessInfo.processInfo.environment[@"HAOGOU_WRITE_MODE"] isEqual:@"bridge"];
    Require(bridge?[parent.identifier isEqual:@"HaoGouSettingsUI"]:parent==Field(HaoGouPrefsController(),@"m_panel"),@"native sheet targets the active settings shell");
    if (Recording) [Opened addObject:@{@"class":NSStringFromClass(sheet.class),@"title":sheet.title ?: @"",@"request":@"sheet",@"parent_present":@YES}];
    // L1 只截获真实 action 的展示请求，避免 AppKit 的 sheet 私有路径显示窗口。
}
static NSArray<NSMenuItem *> *Choices(NSPopUpButton *popup) {
    NSMutableArray *items=[NSMutableArray array];
    for (NSMenuItem *item in popup.itemArray) {
        if (item.hidden || item.separatorItem) continue;
        if (item.hasSubmenu) {
            for (NSMenuItem *child in item.submenu.itemArray) if (!child.hidden && !child.separatorItem) [items addObject:child];
        } else [items addObject:item];
    }
    return items;
}
static NSDictionary *Disk(void) {
    NSString *root=HaoGouPrefsProfileRoot();
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil]) {
        if (![name.pathExtension isEqual:@"plist"]) continue;
        NSData *data=[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:name]];
        id plist=[NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
        result[name]=JSONValue(plist ?: data);
    }
    return result;
}
static NSDictionary *States(NSArray *entries) {
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    for (NSDictionary *entry in entries) {
        NSControl *control=Control(entry);
        NSMutableDictionary *row=[@{@"enabled":@(control.enabled)} mutableCopy];
        if ([control isKindOfClass:NSPopUpButton.class]) {
            row[@"title"]=[(NSPopUpButton *)control titleOfSelectedItem] ?: @"";
            row[@"options"]=[Choices((id)control) valueForKey:@"title"];
        } else if ([control isKindOfClass:NSMatrix.class]) row[@"value"]=@([[(NSMatrix *)control cells] indexOfObjectIdenticalTo:[(NSMatrix *)control selectedCell]]);
        else {
            row[@"value"]=@([(NSButton *)control state]);
            row[@"button_type"]=[[(NSButton *)control cell] valueForKey:@"_buttonType"];
        }
        result[entry[@"key"]]=row;
    }
    return result;
}
static void NativeWrite(NSControl *control,NSInteger value,NSString *title) {
    if ([control isKindOfClass:NSPopUpButton.class]) {
        NSPopUpButton *popup=(id)control;
        NSMenuItem *item=nil;
        for (NSMenuItem *candidate in Choices(popup)) if ([candidate.title isEqual:title]) { item=candidate;break; }
        Require(item!=nil,@"native menu option exists");
        if (item.menu==popup.menu) [popup selectItem:item];
        [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
    } else if ([control isKindOfClass:NSMatrix.class]) {
        NSMatrix *matrix=(id)control;
        NSInteger row=0,column=0;
        Require([matrix getRow:&row column:&column ofCell:matrix.cells[value]],@"matrix cell exists");
        [matrix selectCellAtRow:row column:column];
        [matrix sendAction:matrix.action to:matrix.target];
    } else {
        NSButton *button=(id)control;
        NSInteger type=[[button.cell valueForKey:@"_buttonType"] integerValue];
        if (type!=NSButtonTypeRadio) button.state=value?NSControlStateValueOff:NSControlStateValueOn;
        [button performClick:nil];
    }
}
static NSDictionary *Barrier(NSUInteger sequence) {
    NSDictionary *env=NSProcessInfo.processInfo.environment;
    NSString *token=[NSString stringWithFormat:@"%lu",(unsigned long)sequence];
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:env[@"HAOGOU_WRITE_BARRIER"] object:token userInfo:nil deliverImmediately:YES];
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];
    while (deadline.timeIntervalSinceNow>0) {
        NSData *data=[NSData dataWithContentsOfFile:env[@"HAOGOU_WRITE_ACK"]];
        NSDictionary *ack=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
        if ([ack[@"token"] isEqual:token]) return ack;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.002]];
    }
    Require(NO,@"isolated input process acknowledged notifications");return nil;
}
static void WriteReport(NSDictionary *report) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];
    [data writeToFile:NSProcessInfo.processInfo.environment[@"HAOGOU_WRITE_REPORT"] atomically:YES];
}
__attribute__((constructor)) static void CheckWrites(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[@{@"level":@"L1",@"personal_data_used":@NO} mutableCopy];
        NSMutableArray *rows=[NSMutableArray array];report[@"rows"]=rows;
        Method layoutQuery=nullptr;
        IMP originalLayoutQuery=nullptr;
        @try {
            NSDictionary *env=NSProcessInfo.processInfo.environment;
            BOOL bridge=[env[@"HAOGOU_WRITE_MODE"] isEqual:@"bridge"];
            NSArray *entries=[NSJSONSerialization JSONObjectWithData:[env[@"HAOGOU_BRIDGE_ENTRIES"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            Require(entries.count==50,@"50 entries supplied");
            // Native pages reload when selected; the new shell never selects those toolbar pages.
            if (!bridge) for (NSString *name in @[@"_commonViewViewController",@"m_controllerKeyPress",@"m_controllerAdvance"])
                ((void(*)(id,SEL))objc_msgSend)(Field(HaoGouPrefsController(),name),sel_registerName("reloadPreSet"));
            id<HaoGouSettingsBackend> backend=HaoGouSettingsBackendShared();
            layoutQuery=class_getInstanceMethod(object_getClass(backend),sel_registerName("enabledKeyboardLayoutTitles"));
            Require(layoutQuery!=nullptr,@"keyboard layout query is available");
            ReplayLayoutTitles=[NSSet set];
            originalLayoutQuery=method_setImplementation(layoutQuery,(IMP)ReplayEnabledLayouts);
            NSDictionary<NSString *,HaoGouSettingState *> *states=[backend settingStates];
            HaoGouSettingState *keyboard=states[@"keyboard.layout"];
            Require(keyboard.value>=0 && keyboard.options.count>3,@"keyboard fallback exposes the populated native options and selection");
            for (NSString *title in keyboard.options) Require(![title hasPrefix:@"Item "],@"keyboard menu contains no nib placeholders");
            NSArray<NSString *> *filteredKeyboardChoices=@[keyboard.options.firstObject,keyboard.options.lastObject];
            report[@"initial"]=States(entries);
            Method m=class_getInstanceMethod(NSDistributedNotificationCenter.class,@selector(postNotificationName:object:));Post2=method_setImplementation(m,(IMP)P2);
            m=class_getInstanceMethod(NSDistributedNotificationCenter.class,@selector(postNotificationName:object:userInfo:));Post3=method_setImplementation(m,(IMP)P3);
            m=class_getInstanceMethod(NSDistributedNotificationCenter.class,@selector(postNotificationName:object:userInfo:deliverImmediately:));Post4=method_setImplementation(m,(IMP)P4);
            m=class_getInstanceMethod(NSDistributedNotificationCenter.class,@selector(postNotificationName:object:userInfo:options:));PostOptions=method_setImplementation(m,(IMP)PO);
            OriginalActions=[NSMutableDictionary dictionary];
            for (NSDictionary *entry in entries) {
                NSControl *control=Control(entry);TraceAction(control.target,control.action);
                if ([control isKindOfClass:NSPopUpButton.class]) for (NSMenuItem *item in Choices((id)control)) TraceAction(item.target,item.action);
            }
            method_setImplementation(class_getInstanceMethod(NSApplication.class,@selector(beginSheet:modalForWindow:modalDelegate:didEndSelector:contextInfo:)),(IMP)Sheet);
            for (NSString *name in @[@"makeKeyAndOrderFront:",@"orderFront:"])
                method_setImplementation(class_getInstanceMethod(NSWindow.class,NSSelectorFromString(name)),(IMP)Opening);
            NSMutableArray *steps=[NSMutableArray array];
            for (NSDictionary *entry in entries) if (!Control(entry).enabled)
                [steps addObject:@{@"key":entry[@"key"],@"value":@1,@"blocked":@YES}];
            // Prerequisites use real actions, so dependent controls retain their native enabled state.
            for (NSArray *prep in @[@[@"menubar.countIcon",@1],@[@"desktop.bar",@1],@[@"pinyin.mode",@1],@[@"fuzzy.enabled",@1],@[@"symbol.enabled",@1],@[@"apps.englishPunctuation",@1],@[@"apps.hideInline",@1],@[@"apps.autoEnglish",@1],@[@"phrase.enabled",@1]])
                [steps addObject:@{@"key":prep[0],@"value":prep[1],@"preparation":@YES}];
            for (NSDictionary *entry in entries) {
                if ([entry[@"key"] isEqual:@"smart.newWord"]) [steps addObject:@{@"key":@"smart.frequency",@"value":@0,@"preparation":@YES}];
                if ([entry[@"key"] isEqual:@"keyboard.layout"])
                    for (NSString *title in filteredKeyboardChoices)
                        [steps addObject:@{@"key":@"keyboard.layout",@"value":@([keyboard.options indexOfObject:title]),@"title":title,@"filtered_keyboard":@YES}];
                HaoGouSettingState *state=states[entry[@"key"]];
                NSArray *values=state.kind==HaoGouSettingKindAction?@[@0]:state.kind==HaoGouSettingKindToggle?@[@1,@0,@1]:nil;
                if ([entry[@"key"] isEqual:@"menubar.total"] || [entry[@"key"] isEqual:@"menubar.today"]) values=@[@1,@1];
                if (!values) {
                    NSMutableArray *choices=[NSMutableArray array];
                    for (NSInteger i=0;i<(NSInteger)state.options.count;i++) [choices addObject:@(i)];
                    values=choices;
                }
                for (NSNumber *value in values) {
                    NSMutableDictionary *step=[@{@"key":entry[@"key"],@"value":value} mutableCopy];
                    if (state.kind==HaoGouSettingKindChoice) step[@"title"]=state.options[value.integerValue];
                    [steps addObject:step];
                }
            }
            NSUInteger sequence=0;
            Barrier(sequence++);
            for (NSDictionary *step in steps) {
                NSString *key=step[@"key"];
                NSDictionary *entry=nil;
                for (NSDictionary *candidate in entries) if ([candidate[@"key"] isEqual:key]) entry=candidate;
                NSControl *control=Control(entry);
                if (!bridge) {
                    NSInteger page=[@{@"Common":@1,@"KeyPress":@2,@"Advance":@3}[entry[@"owner"]] integerValue];
                    ((void(*)(id,SEL,NSInteger))objc_msgSend)(HaoGouPrefsController(),sel_registerName("toolbarWillSwitchToIndex:"),page);
                }
                NSMutableDictionary *row=[step mutableCopy];[rows addObject:row];
                row[@"enabled_before"]=@(control.enabled);
                Require(control.enabled!=[step[@"blocked"] boolValue],[NSString stringWithFormat:@"%@ has expected enabled state",key]);
                if ([key isEqual:@"keyboard.layout"]) {
                    BOOL filtered=[step[@"filtered_keyboard"] boolValue];
                    ReplayLayoutTitles=filtered?[NSSet setWithArray:filteredKeyboardChoices]:[NSSet set];
                    if (filtered) {
                        NSMutableSet *allowed=[ReplayLayoutTitles mutableCopy];
                        [allowed addObject:[(NSPopUpButton *)control titleOfSelectedItem]];
                        NSArray *choices=[backend settingStates][key].options;
                        Require([allowed isEqual:[NSSet setWithArray:choices]] && choices.count==allowed.count,@"filtered keyboard replay shows enabled choices plus current");
                    }
                }
                NSDictionary *beforeStates=States(entries);
                NSView *parent=control.superview;NSWindow *window=control.window;
                Posts=[NSMutableArray array];Actions=[NSMutableArray array];Opened=[NSMutableArray array];
                Recording=YES;
                @try {
                    if (bridge) {
                        if (states[key].kind==HaoGouSettingKindAction) [HaoGouSettingsBackendShared() performSettingAction:key];
                        else {
                            NSInteger value=[step[@"value"] integerValue];
                            if (step[@"title"]) value=[[HaoGouSettingsBackendShared() settingStates][key].options indexOfObject:step[@"title"]];
                            [HaoGouSettingsBackendShared() setSettingValue:value forKey:key];
                        }
                    } else if ([step[@"blocked"] boolValue]) [(NSButton *)control performClick:nil];
                    else {
                        if ([step[@"value"] boolValue] && ([key isEqual:@"menubar.total"] || [key isEqual:@"menubar.today"])) {
                            NSString *peer=[key isEqual:@"menubar.total"]?@"menubar.today":@"menubar.total";
                            for (NSDictionary *candidate in entries) if ([candidate[@"key"] isEqual:peer] && [(NSButton *)Control(candidate) state]==NSControlStateValueOn) NativeWrite(Control(candidate),0,nil);
                        }
                        NativeWrite(control,[step[@"value"] integerValue],step[@"title"]);
                    }
                } @finally { Recording=NO; }
                Require(control.superview==parent && control.window==window,@"native action restores control hierarchy");
                row[@"received"]=Barrier(sequence++)[@"notifications"];
                NSDictionary *afterStates=States(entries);
                NSMutableDictionary *changes=[NSMutableDictionary dictionary];
                for (NSString *stateKey in beforeStates) if (![beforeStates[stateKey] isEqual:afterStates[stateKey]]) changes[stateKey]=afterStates[stateKey];
                row[@"state_changes"]=changes;row[@"own_state"]=afterStates[key];
                row[@"disk"]=Disk();row[@"notifications"]=Posts;row[@"actions"]=Actions;row[@"opened"]=Opened;row[@"states"]=afterStates;
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.15]];
                id config=((id(*)(id,SEL))objc_msgSend)((id)objc_getClass("SGInputConfig"),sel_registerName("sharedInstance"));
                ((void(*)(id,SEL))objc_msgSend)(config,sel_registerName("loadConfig"));
                for (NSString *name in @[@"_commonViewViewController",@"m_controllerKeyPress",@"m_controllerAdvance"])
                    ((void(*)(id,SEL))objc_msgSend)(Field(HaoGouPrefsController(),name),sel_registerName("reloadPreSet"));
                row[@"reloaded_states"]=States(entries);
                row[@"reloaded_bridge"]=@([HaoGouSettingsBackendShared() settingStates][key].value);
                if ([key isEqual:@"menubar.total"] || [key isEqual:@"menubar.today"])
                    Require([afterStates[@"menubar.total"][@"value"] integerValue]+[afterStates[@"menubar.today"][@"value"] integerValue]==1,@"exactly one counter source remains selected");
                for (NSWindow *candidate in NSApp.windows) Require(!candidate.visible,@"no replay step displays a window");
            }
            for (NSWindow *window in NSApp.windows) Require(!window.visible,@"all windows stay hidden");
            Require(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"settings never activate");
            report[@"passed"]=@YES;
        } @catch (NSException *exception) {report[@"passed"]=@NO;report[@"error"]=exception.reason ?: exception.name;}
        @finally { if (originalLayoutQuery) method_setImplementation(layoutQuery,originalLayoutQuery); }
        WriteReport(report);
    });
}
