#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP ActivateOriginal;
static IMP HandleOriginal;
static NSMutableArray *States;
static unsigned long Activations, Events, Consumed;
static IMP ServerAllocOriginal, ServerInitOriginal;
static NSString *ServerName, *ServerBundle;
static BOOL ServerCreated;

static id Object(id target, const char *selector) {
    return ((id(*)(id,SEL))objc_msgSend)(target,sel_registerName(selector));
}
static NSInteger Integer(id target, const char *selector) {
    return ((NSInteger(*)(id,SEL))objc_msgSend)(target,sel_registerName(selector));
}
static void WriteState(NSString *phase) {
    @autoreleasepool {
        const char *path=getenv("SGOFF_FRONTEND_REPORT");
        if (!path) return;
        id source=Object((id)objc_getClass("SGInputSourceSwitch"),"sharedInstance");
        id status=Object((id)objc_getClass("SGInputStatus"),"sharedInstance");
        id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
        NSMutableDictionary *state=[NSMutableDictionary dictionaryWithDictionary:@{
            @"phase":phase, @"using_offline_source":@(Integer(source,"isUsingSogou")),
            @"input_status":@(Integer(status,"currentInputStatus")),
            @"sginputMode":@(Integer(status,"sginputMode")),
            @"pyStatus":@(Integer(status,"pyStatus")), @"enStatus":@(Integer(status,"enStatus")),
            @"autoEnStatus":@(Integer(status,"autoEnStatus")),
            @"events_received":@(Events), @"events_consumed":@(Consumed), @"activations":@(Activations)
        }];
        state[@"server_name"]=ServerName ?: @"";
        state[@"server_bundle"]=ServerBundle ?: @"";
        state[@"server_created"]=@(ServerCreated);
        for (NSString *key in @[@"keyEnCnSwitch",@"keyEnglishInputSwitch",@"keyAutoEngMode",@"keyPressValue"]) {
            id value=((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),key);
            if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]]) state[key]=value;
        }
        if (!States) States=[NSMutableArray array];
        if (States.count<32) [States addObject:state];
        NSData *data=[NSJSONSerialization dataWithJSONObject:States options:NSJSONWritingPrettyPrinted error:nil];
        [data writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
    }
}
static void Activate(id self, SEL selector, id sender) {
    Activations++;
    ((void(*)(id,SEL,id))ActivateOriginal)(self,selector,sender);
    WriteState(@"activation");
}
static BOOL TraceHandleEvent(id self, SEL selector, NSEvent *event, id client) {
    Events++;
    BOOL handled=((BOOL(*)(id,SEL,id,id))HandleOriginal)(self,selector,event,client);
    if (handled) Consumed++;
    WriteState(@"event");
    return handled;
}
static id TraceServerInit(id self,SEL selector,NSString *name,NSString *bundle) {
    ServerName=[name copy];ServerBundle=[bundle copy];
    id result=((id(*)(id,SEL,id,id))ServerInitOriginal)(self,selector,name,bundle);
    ServerCreated=result!=nil;
    WriteState(@"server_initialized");
    return result;
}
static id TraceServerAlloc(id self,SEL selector) {
    id instance=((id(*)(id,SEL))ServerAllocOriginal)(self,selector);
    Class concrete=object_getClass(instance);
    SEL initialize=sel_registerName("initWithName:bundleIdentifier:");
    Method method=class_getInstanceMethod(concrete,initialize);
    if (method && !ServerInitOriginal) {
        ServerInitOriginal=method_getImplementation(method);
        class_replaceMethod(concrete,initialize,(IMP)TraceServerInit,method_getTypeEncoding(method));
    }
    return instance;
}
__attribute__((constructor)) static void InstallTrace(void) {
    Class server=objc_getClass("IMKServer");
    Method allocation=class_getClassMethod(server,@selector(alloc));
    if (allocation) {
        ServerAllocOriginal=method_getImplementation(allocation);
        class_replaceMethod(object_getClass(server),@selector(alloc),(IMP)TraceServerAlloc,method_getTypeEncoding(allocation));
    }
    Class cls=objc_getClass("SogouInputController");
    ActivateOriginal=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("activateServer:")),(IMP)Activate);
    HandleOriginal=method_setImplementation(class_getInstanceMethod(cls,sel_registerName("handleEvent:client:")),(IMP)TraceHandleEvent);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{WriteState(@"startup");});
}
