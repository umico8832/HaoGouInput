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
    if(![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqual:@"0"])
        [NSUserDefaults.standardUserDefaults setObject:@"backup" forKey:@"HaoGouSettingsUIPage"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSString *root=[NSString stringWithUTF8String:getenv("HAOGOU_BACKUP_TEST_ROOT")];
        id controller=Value((id)NSClassFromString(@"SGOfflinePreferencesRuntime"),"currentController");
        NSWindow *panel=Value(controller,"m_panel");
        BOOL newInterface=![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqual:@"0"];
        if(newInterface){
            panel=nil;
            for(NSWindow *window in NSApp.windows)if([window.identifier isEqual:@"HaoGouSettingsUI"])panel=window;
        }
        NSButton *button=Button(panel.contentView);
        BOOL passed=newInterface?(panel && [panel.title isEqual:@"备份与恢复"]):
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
        if(passed){
            if(newInterface)[HaoGouSettingsBackendShared() openBackup];
            else passed=[NSApp sendAction:button.action to:button.target from:button];
        }
        NSDictionary *report=@{@"passed":@(passed && background),@"background":@(background),@"interface":newInterface?@"new":@"legacy",
            @"action_path":newInterface?@"settings backend openBackup":@"native button target/action"};
        [[NSJSONSerialization dataWithJSONObject:report options:0 error:nil] writeToFile:[root stringByAppendingPathComponent:@"backup-ui.json"] atomically:YES];
    });
}
