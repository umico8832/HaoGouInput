#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "settings_ui_bridge.h"

static id Value(id object,const char *selector) {return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(selector));}
static NSButton *Button(NSView *view) {
    if ([view.identifier isEqual:@"haogouDataBackup"]) return (NSButton *)view;
    for (NSView *child in view.subviews) {NSButton *button=Button(child);if(button)return button;}
    return nil;
}
__attribute__((constructor)) static void Start(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSString *root=[NSString stringWithUTF8String:getenv("HAOGOU_BACKUP_TEST_ROOT")];
        id controller=Value((id)NSClassFromString(@"SGOfflinePreferencesRuntime"),"currentController");
        NSWindow *panel=Value(controller,"m_panel");
        BOOL newInterface=![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqual:@"0"];
        NSString *action=NSProcessInfo.processInfo.environment[@"HAOGOU_BACKUP_TEST_ACTION"] ?: @"choose";
        if(newInterface){
            panel=nil;
            for(NSWindow *window in NSApp.windows)if([window.identifier isEqual:@"HaoGouSettingsUI"])panel=window;
        }
        NSButton *button=Button(panel.contentView);
        BOOL passed=newInterface?panel!=nil:
            (button && [button.title isEqual:@"备份与恢复…"] && button.isEnabled && button.target && button.action);
        for(NSString *appearance in newInterface?@[]:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]) {
            panel.appearance=[NSAppearance appearanceNamed:appearance];
            [panel.contentView layoutSubtreeIfNeeded];
            [panel.contentView displayIfNeeded];
            [panel.effectiveAppearance performAsCurrentDrawingAppearance:^{
                NSBitmapImageRep *bitmap=[panel.contentView bitmapImageRepForCachingDisplayInRect:panel.contentView.bounds];
                [panel.contentView cacheDisplayInRect:panel.contentView.bounds toBitmapImageRep:bitmap];
                NSImage *image=[[NSImage alloc] initWithSize:panel.contentView.bounds.size];
                [image lockFocus];[NSColor.windowBackgroundColor setFill];NSRectFill(panel.contentView.bounds);
                [[[NSImage alloc] initWithCGImage:bitmap.CGImage size:panel.contentView.bounds.size] drawInRect:panel.contentView.bounds];
                [image unlockFocus];
                NSData *png=[[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                [png writeToFile:[root stringByAppendingPathComponent:[appearance stringByAppendingString:@"-backup.png"]] atomically:YES];
            }];
        }
        BOOL background=!panel.isVisible && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid();
        for(NSWindow *window in NSApp.windows)background &= !window.isVisible;
        BOOL simulatedVisible=NO;NSString *message=nil;
        id<HaoGouSettingsBackend> backend=HaoGouSettingsBackendShared();
        NSDate *date=newInterface?backend.lastBackupDate:nil;
        if(passed && ![action isEqual:@"date"]){
            if(newInterface){
                // 后台窗口始终隐藏且不能成为主窗口；让它按前台状态自报，覆盖用户在前台打开设置后点备份的情形。
                Class visible=objc_allocateClassPair(object_getClass(panel),"HaoGouBackupProbeVisibleWindow",0);
                for(NSString *name in @[@"isVisible",@"canBecomeKeyWindow"])
                    class_addMethod(visible,NSSelectorFromString(name),imp_implementationWithBlock(^BOOL(id self){return YES;}),"c@:");
                objc_registerClassPair(visible);
                object_setClass(panel,visible);
                if ([action isEqual:@"export"]) [backend exportBackup];
                else if ([action isEqual:@"import"]) [backend importBackup];
                else [backend openBackup];
                simulatedVisible=panel.isVisible;
                message=backend.statusMessage;
                passed=simulatedVisible && !message;
            }
            else passed=[NSApp sendAction:button.action to:button.target from:button];
        }
        NSDictionary *report=@{@"passed":@(passed && background),@"background":@(background),@"interface":newInterface?@"new":@"legacy",
            @"simulated_visible":@(simulatedVisible),@"message":message?:NSNull.null,@"action":action,
            @"last_backup_date":date?(id)@(date.timeIntervalSince1970):NSNull.null};
        [[NSJSONSerialization dataWithJSONObject:report options:0 error:nil] writeToFile:[root stringByAppendingPathComponent:@"backup-ui.json"] atomically:YES];
    });
}
