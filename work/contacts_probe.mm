#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <initializer_list>
#include <unistd.h>

static IMP AddressBookGuards[2];
static unsigned long AddressBookCalls;

static id CountAddressBook(id object, SEL selector) {
    __atomic_add_fetch(&AddressBookCalls,1,__ATOMIC_RELAXED);
    unsigned index=selector==sel_registerName("sharedAddressBook")?0:1;
    return ((id(*)(id,SEL))AddressBookGuards[index])(object,selector);
}
static id Object(id receiver,const char *selector) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector));
}
static void SuppressWindow(id window,SEL selector,id sender) { [window orderOut:nil]; }
static void SuppressKeyWindow(id window,SEL selector) { [window orderOut:nil]; }
static void SuppressActivation(id app,SEL selector,BOOL active) {}

static void TestContactPaths(void) {
    NSMutableDictionary *report=[NSMutableDictionary dictionary];
    @try {
        report[@"address_book_calls_at_startup"]=@(__atomic_load_n(&AddressBookCalls,__ATOMIC_RELAXED));
        id config=Object((id)objc_getClass("SGInputConfig"),"sharedInstance");
        BOOL disabled=YES;
        for (NSString *key in @[@"keyEnableContactFunction",@"keyEnablePhoneCandidate",@"keyHasContactAuthorization"]) {
            ((void(*)(id,SEL,int,id))objc_msgSend)(config,sel_registerName("setIntObject:forKey:"),1,key);
            id value=((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),key);
            disabled &= value && [value intValue]==0;
        }
        report[@"contacts_remain_disabled_with_enabled_stored_flags"]=@(disabled);
        if (getenv("SGOFF_CONTACTS_PREFS")) {
            id controller=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
            id advanced=Object(controller,"m_controllerAdvance");
            if (!advanced) @throw [NSException exceptionWithName:@"MissingAdvancedSettings" reason:nil userInfo:nil];
            NSButton *button=[NSButton new]; button.state=NSControlStateValueOn;
            NSNotification *notification=[NSNotification notificationWithName:@"offline-contact-test" object:nil userInfo:@{@"keyEnablePhoneCandidate":@1,@"keyHasContactAuthorization":@1}];
            for (NSString *name in @[@"setContactAllFunction:",@"setEnableContactPhone:",@"accessContanceHelpInfo:",@"enableContanctPhone:",@"setContactAuthorization:"]) {
                id value=[name hasPrefix:@"setContact"] || [name isEqualToString:@"setEnableContactPhone:"]?button:notification;
                ((void(*)(id,SEL,id))objc_msgSend)(advanced,NSSelectorFromString(name),value);
            }
            report[@"legacy_settings_actions_exercised"]=@5;
        } else {
            id engine=Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine");
            id py=Object(engine,"pyEngine");
            id listener=Object((id)objc_getClass("SGNotificationListenerManager"),"sharedInstance");
            report[@"contact_manager_singleton_absent"]=@(Object((id)objc_getClass("SGContactManager"),"sharedInstance")==nil);
            for (unsigned i=0;i<5;i++) {
                ((void(*)(id,SEL))objc_msgSend)(py,sel_registerName("reloadUserPreferenceSettings"));
                ((void(*)(id,SEL,BOOL,BOOL))objc_msgSend)(py,sel_registerName("setEnableContactAllFunction:isSettingDefault:"),YES,NO);
                ((void(*)(id,SEL,BOOL,BOOL))objc_msgSend)(py,sel_registerName("syncContacts:showNotify:"),YES,YES);
                ((void(*)(id,SEL,id))objc_msgSend)(listener,sel_registerName("authContacts:"),nil);
            }
            report[@"contact_engine_switch_off"]=@(!((BOOL(*)(id,SEL))objc_msgSend)(py,sel_registerName("enableContactAllFunction")));
            id manager=class_createInstance(objc_getClass("SGContactManager"),0);
            ((void(*)(id,SEL,BOOL,BOOL))objc_msgSend)(manager,sel_registerName("synchronizeContact:showNotify:"),YES,YES);
            ((void(*)(id,SEL,BOOL,BOOL))objc_msgSend)(manager,sel_registerName("syncContancAction:showNotify:"),YES,YES);
            ((void(*)(id,SEL,BOOL))objc_msgSend)(manager,sel_registerName("syncContactsWithNotify:"),YES);
            ((void(*)(id,SEL,id))objc_msgSend)(manager,sel_registerName("contactsChange:"),nil);
            ((void(*)(id,SEL,id))objc_msgSend)(manager,sel_registerName("addOneAddress:"),nil);
            report[@"legacy_engine_and_manager_paths_exercised"]=@25;
        }
        unsigned long before=__atomic_load_n(&AddressBookCalls,__ATOMIC_RELAXED);
        report[@"address_book_calls_after_legacy_paths"]=@(before);
        Class book=objc_getClass("ABAddressBook");
        BOOL guardsReturnNil=YES;
        for (const char *name : {"sharedAddressBook","addressBook"}) guardsReturnNil &= Object((id)book,name)==nil;
        report[@"system_accessors_return_nil"]=@(guardsReturnNil);
        report[@"guard_checks"]=@(__atomic_load_n(&AddressBookCalls,__ATOMIC_RELAXED)-before);
        report[@"passed"]=@(before==0 && disabled && guardsReturnNil &&
            (getenv("SGOFF_CONTACTS_PREFS") || ([report[@"contact_manager_singleton_absent"] boolValue] && [report[@"contact_engine_switch_off"] boolValue])));
        report[@"status"]=@"completed";
    } @catch (NSException *error) {
        report[@"status"]=@"exception"; report[@"exception_name"]=error.name; report[@"passed"]=@NO;
    }
    NSString *path=[NSString stringWithUTF8String:getenv("SGOFF_CONTACTS_REPORT")];
    [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
}

__attribute__((constructor)) static void InstallContactProbe(void) {
    @autoreleasepool {
        Class book=objc_getClass("ABAddressBook");
        if (!book) _exit(76);
        unsigned index=0;
        for (const char *name : {"sharedAddressBook","addressBook"}) {
            Method method=class_getClassMethod(book,sel_registerName(name));
            IMP guard=method_getImplementation(method);
            Dl_info info;
            // Only wrap the denial shim; never call an unguarded system accessor.
            if (!dladdr((const void *)guard,&info) || !info.dli_fname ||
                (!strstr(info.dli_fname,"HaoGou.dylib") && !strstr(info.dli_fname,"HaoGouPrefs.dylib"))) _exit(76);
            AddressBookGuards[index++]=method_setImplementation(method,(IMP)CountAddressBook);
        }
        if (getenv("SGOFF_CONTACTS_PREFS")) {
            class_replaceMethod([NSWindow class],sel_registerName("makeKeyAndOrderFront:"),(IMP)SuppressWindow,"v@:@");
            class_replaceMethod([NSWindow class],sel_registerName("orderFront:"),(IMP)SuppressWindow,"v@:@");
            class_replaceMethod([NSWindow class],sel_registerName("makeKeyWindow"),(IMP)SuppressKeyWindow,"v@:");
            class_replaceMethod([NSWindow class],sel_registerName("orderFrontRegardless"),(IMP)SuppressKeyWindow,"v@:");
            class_replaceMethod([NSApplication class],sel_registerName("activateIgnoringOtherApps:"),(IMP)SuppressActivation,"v@:B");
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC),dispatch_get_main_queue(),^{TestContactPaths();});
    }
}
