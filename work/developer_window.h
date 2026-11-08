#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>

static inline NSScreen *HaoGouDeveloperScreen(void) {
    for (NSScreen *screen in NSScreen.screens) {
        NSNumber *number=screen.deviceDescription[@"NSScreenNumber"];
        if (number && CGDisplayIsBuiltin(number.unsignedIntValue)) return screen;
    }
    return nil;
}

static inline BOOL HaoGouPlaceDeveloperWindow(NSWindow *window) {
    NSScreen *screen=HaoGouDeveloperScreen();
    if (!screen) return NO;
    NSRect available=NSInsetRect(screen.visibleFrame,12,12);
    NSSize size=window.frame.size;
    size.width=MIN(size.width,available.size.width);
    size.height=MIN(size.height,available.size.height);
    NSRect frame=NSMakeRect(NSMidX(available)-size.width/2,NSMidY(available)-size.height/2,size.width,size.height);
    [window setFrame:frame display:NO];
    return YES;
}

static inline AXUIElementRef HaoGouFocusedWindow(NSRunningApplication *application) {
    if (!application || application.terminated || application.processIdentifier==getpid()) return NULL;
    AXUIElementRef root=AXUIElementCreateApplication(application.processIdentifier);
    AXUIElementSetMessagingTimeout(root,0.15);
    CFTypeRef result=NULL;
    AXUIElementCopyAttributeValue(root,kAXFocusedWindowAttribute,&result);
    CFRelease(root);
    return result?(AXUIElementRef)result:NULL;
}

static inline void HaoGouRestoreDeveloperFocus(NSRunningApplication *original,AXUIElementRef window,NSSet<NSNumber *> *ownedPIDs) {
    NSRunningApplication *current=NSWorkspace.sharedWorkspace.frontmostApplication;
    if (![ownedPIDs containsObject:@(current.processIdentifier)] || !original || original.terminated) return;
    [original activateWithOptions:0];
    if (window) AXUIElementPerformAction(window,kAXRaiseAction);
}
