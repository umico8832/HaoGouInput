#import "local_settings.h"
#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static BOOL Fail(NSError **error,NSInteger code) {
    if (error) *error=[NSError errorWithDomain:@"dev.haogou.settings" code:code userInfo:nil];
    return NO;
}
static id Object(id receiver,const char *selector) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector));
}
static BOOL ABI(Class cls,BOOL shared,const char *name,const char *encoding) {
    Method method=shared?class_getClassMethod(cls,sel_registerName(name)):class_getInstanceMethod(cls,sel_registerName(name));
    return method && strcmp(method_getTypeEncoding(method),encoding)==0;
}
static NSDictionary *Keys(void) {
    return @{@"language":@"keyDefaultCnEn",@"script":@"keyDefaultJianFan",@"width":@"keyDefaultShape",@"theme":@"keyAppearanceMode"};
}
static id Config(NSError **error) {
    if (error) *error=nil;
    if (!NSThread.isMainThread) { Fail(error,1); return nil; }
    Class cls=objc_getClass("SGInputConfig");
    if (!ABI(cls,YES,"sharedInstance","@16@0:8") || !ABI(cls,NO,"objectForKey:","@24@0:8@16") ||
        !ABI(cls,NO,"addObject:","v24@0:8@16") || !ABI(cls,NO,"saveConfig","v16@0:8") ||
        !ABI(cls,NO,"preferencefilePath","@16@0:8")) { Fail(error,2); return nil; }
    return Object((id)cls,"sharedInstance");
}
NSDictionary<NSString *,NSString *> *HaoGouReadLocalSettings(NSError **error) {
    id config=Config(error); if (!config) return nil;
    NSMutableDictionary *values=[NSMutableDictionary dictionary];
    for (NSString *key in Keys()) {
        id value=((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),Keys()[key]);
        if ([value isKindOfClass:NSString.class]) values[key]=value;
        else if ([value isKindOfClass:NSNumber.class]) values[key]=[value stringValue];
    }
    if (![values[@"theme"] isEqual:@"1"] && ![values[@"theme"] isEqual:@"2"]) {
        NSString *appearance=[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua,NSAppearanceNameAqua]];
        values[@"theme"]=[appearance isEqual:NSAppearanceNameDarkAqua]?@"2":@"1";
    }
    return [values copy];
}
BOOL HaoGouApplyLocalSettings(NSDictionary<NSString *,NSString *> *changes,NSError **error) {
    id config=Config(error); if (!config) return NO;
    if (![changes isKindOfClass:NSDictionary.class] || !changes.count) return Fail(error,3);
    NSMutableDictionary *native=[NSMutableDictionary dictionary],*previous=[NSMutableDictionary dictionary];
    for (NSString *key in changes) {
        NSString *name=Keys()[key],*value=changes[key];
        NSArray *allowed=[key isEqual:@"theme"]?@[@"1",@"2"]:@[@"0",@"1"];
        if (!name || ![value isKindOfClass:NSString.class] || ![allowed containsObject:value]) return Fail(error,3);
        native[name]=value;
        id old=((id(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("objectForKey:"),name);
        if (!old) return Fail(error,2);
        previous[name]=old;
    }
    id receiver=NSApp.delegate;
    SEL apply=sel_registerName("changePreferenceSet:");
    if (!ABI([receiver class],NO,"changePreferenceSet:","v24@0:8@16")) {
        Class listener=objc_getClass("SGNotificationListenerManager");
        if (!ABI(listener,YES,"sharedInstance","@16@0:8") || !ABI(listener,NO,"setPreferencesInSogouInput:","v24@0:8@16")) return Fail(error,2);
        receiver=Object((id)listener,"sharedInstance");
        apply=sel_registerName("setPreferencesInSogouInput:");
    }
    ((void(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("addObject:"),native);
    ((void(*)(id,SEL))objc_msgSend)(config,sel_registerName("saveConfig"));
    NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:Object(config,"preferencefilePath")];
    BOOL persisted=saved!=nil;
    for (NSString *key in native) persisted &= [saved[key] isEqual:native[key]];
    if (!persisted) {
        ((void(*)(id,SEL,id))objc_msgSend)(config,sel_registerName("addObject:"),previous);
        return Fail(error,4);
    }
    id payload=apply==sel_registerName("changePreferenceSet:")?native:[NSNotification notificationWithName:@"HaoGouLocalSettings" object:nil userInfo:native];
    ((void(*)(id,SEL,id))objc_msgSend)(receiver,apply,payload);
    return YES;
}
