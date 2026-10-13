#import "developer_window.h"

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSRunningApplication *before=NSWorkspace.sharedWorkspace.frontmostApplication;
        NSWindow *window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,580,250) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed=NO;
        BOOL placed=HaoGouPlaceDeveloperWindow(window);
        NSScreen *screen=HaoGouDeveloperScreen();
        BOOL fits=placed && NSContainsRect(screen.visibleFrame,window.frame);
        BOOL unchanged=before.processIdentifier==NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
        NSDictionary *result=@{@"built_in_display_available":@(screen!=nil),@"window_fits_built_in_display":@(fits),@"foreground_unchanged":@(unchanged),@"window_shown":@(window.visible)};
        NSData *data=[NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
        puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
        [window close];
        return fits && unchanged?0:1;
    }
}
