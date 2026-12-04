#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "ui_helpers.h"
#include <initializer_list>

static void NoActivation(id object,SEL selector,BOOL flag) {}
static void NoOrdering(id object,SEL selector,id sender) {}
static BOOL BackgroundPolicy(id object,SEL selector,NSApplicationActivationPolicy policy) {
    return YES;
}

static NSMutableArray *Results;
static NSUInteger LayoutStep;
static id Object(id receiver,const char *selector) { return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector)); }
static void Describe(NSView *view,NSView *root,NSMutableArray *rows,NSInteger depth,BOOL parentHidden) {
    BOOL hidden=parentHidden || view.hidden;
    NSMutableDictionary *row=[@{@"class":NSStringFromClass(view.class),@"frame":NSStringFromRect([view convertRect:view.bounds toView:root]),@"depth":@(depth),@"hidden":@(hidden)} mutableCopy];
    if ([view isKindOfClass:NSControl.class]) row[@"action"]=NSStringFromSelector([(NSControl *)view action]) ?: @"";
    if ([view isKindOfClass:NSButton.class]) row[@"text"]=[(NSButton *)view title] ?: @"";
    if ([view isKindOfClass:NSTextField.class]) row[@"text"]=[(NSTextField *)view stringValue] ?: @"";
    [rows addObject:row];
    if ([view isKindOfClass:NSControl.class]) return;
    for (NSView *child in view.subviews) Describe(child,root,rows,depth+1,hidden);
}
static void Labels(NSView *view,NSMutableArray *labels) {
    if (view.hidden) return;
    if ([view isKindOfClass:[NSButton class]]) [labels addObject:[(NSButton *)view title] ?: @""];
    if ([view isKindOfClass:[NSTextField class]] && ![(NSTextField *)view isEditable]) [labels addObject:[(NSTextField *)view stringValue] ?: @""];
    for (NSView *child in view.subviews) Labels(child,labels);
}
static NSUInteger InterfaceControls(NSView *view) {
    NSUInteger count=([view.identifier isEqual:@"haogouCandidateTheme"] || [view.identifier isEqual:@"haogouWindowMode"])?1:0;
    for (NSView *child in view.subviews) count+=InterfaceControls(child);
    return count;
}
static void InspectPage(NSInteger index) {
    const char *raw=getenv("SGOFF_UI_TEST_REPORT"); if (!raw) return;
    id controller=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
    if (!controller) return;
    NSToolbar *toolbar=Object(controller,"m_toolbar");
    if (index>=toolbar.items.count) return;
    toolbar.selectedItemIdentifier=toolbar.items[index].itemIdentifier;
    ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),index);
    NSWindow *panel=Object(controller,"m_panel");
    [panel.contentView layoutSubtreeIfNeeded];
    [panel.contentView displayIfNeeded];
    NSView *document=[panel.contentView isKindOfClass:NSScrollView.class]?[(NSScrollView *)panel.contentView documentView]:panel.contentView;
    NSMutableArray *labels=[NSMutableArray array]; Labels(panel.contentView,labels);
    NSMutableArray *remote=[NSMutableArray array];
    for (NSString *label in labels) for (NSString *token in @[@"登录",@"账号",@"跨设备",@"云候选",@"自动更新",@"皮肤商城",@"语音",@"斗图",@"手写",@"截图",@"OCR",@"通讯录",@"联系人",@"访问权限"])
        if ([label containsString:token]) { [remote addObject:label]; break; }
    if (!Results) Results=[NSMutableArray array];
    NSMutableArray *toolbarLabels=[NSMutableArray array];
    for (NSToolbarItem *item in toolbar.items) [toolbarLabels addObject:item.label ?: @""];
    NSMutableDictionary *result=[@{@"index":@(index),@"toolbar_label":toolbar.items[index].label ?: @"",@"visible_label_count":@(labels.count),@"unexpected_remote_labels":remote,
        @"toolbar_labels":toolbarLabels,@"window_width":@(panel.frame.size.width),@"window_height":@(panel.frame.size.height),@"window_left":@(panel.frame.origin.x),@"window_top":@(NSMaxY(panel.frame)),
        @"content_width":@(panel.contentView.bounds.size.width),@"min_content_width":@(panel.contentMinSize.width),@"max_content_width":@(panel.contentMaxSize.width),
        @"document_height":@(document.bounds.size.height),@"resizable":@((panel.styleMask&NSWindowStyleMaskResizable)!=0),@"minimizable":@((panel.styleMask&NSWindowStyleMaskMiniaturizable)!=0)} mutableCopy];
    result[@"min_content_height"]=@(panel.contentMinSize.height);
    result[@"max_content_height"]=@(panel.contentMaxSize.height);
    result[@"content_height"]=@(panel.contentView.bounds.size.height);
    result[@"zoom_enabled"]=@([panel standardWindowButton:NSWindowZoomButton].enabled);
    result[@"window_class"]=NSStringFromClass(panel.class);
    result[@"speed_setting_removed"]=@(![labels containsObject:@"输入速度"]);
    result[@"interface_controls"]=@(InterfaceControls(panel.contentView));
    result[@"titlebar_accessories"]=@(panel.titlebarAccessoryViewControllers.count);
    BOOL allWithin=YES;
    NSMutableArray *intervals=[NSMutableArray array];
    for (NSView *child in document.subviews) if (!child.hidden && child.frame.size.width>0 && child.frame.size.height>0) {
        allWithin &= NSContainsRect(document.bounds,child.frame);
        [intervals addObject:[NSValue valueWithRect:child.frame]];
    }
    [intervals sortUsingComparator:^NSComparisonResult(NSValue *a,NSValue *b){return NSMinY(a.rectValue)<NSMinY(b.rectValue)?NSOrderedAscending:NSMinY(a.rectValue)>NSMinY(b.rectValue)?NSOrderedDescending:NSOrderedSame;}];
    CGFloat end=0,gap=0;
    for (NSValue *value in intervals) {NSRect frame=value.rectValue;if(end>0)gap=MAX(gap,NSMinY(frame)-end);end=MAX(end,NSMaxY(frame));}
    result[@"all_controls_within_document"]=@(allWithin);
    result[@"largest_internal_vertical_gap"]=@(gap);
    if (index==0) {
        BOOL withinBounds=YES;
        for (NSView *child in document.subviews) withinBounds &= NSContainsRect(document.bounds,child.frame);
        result[@"statistics_controls_within_bounds"]=@(withinBounds);
    }
    if (getenv("HAOGOU_LAYOUT_DUMP")) {
        NSMutableArray *rows=[NSMutableArray array];Describe(document,document,rows,0,NO);
        result[@"layout_tree"]=rows;
    }
    [Results addObject:result];
    NSString *directory=[[NSString stringWithUTF8String:raw] stringByDeletingLastPathComponent];
    NSBitmapImageRep *bitmap=[panel.contentView bitmapImageRepForCachingDisplayInRect:panel.contentView.bounds];
    [panel.contentView cacheDisplayInRect:panel.contentView.bounds toBitmapImageRep:bitmap];
    NSBitmapImageRep *preview=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:bitmap.pixelsWide pixelsHigh:bitmap.pixelsHigh bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    preview.size=bitmap.size;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:preview];
    [panel.effectiveAppearance performAsCurrentDrawingAppearance:^{
        [NSColor.windowBackgroundColor setFill];
        NSRectFill(NSMakeRect(0,0,preview.size.width,preview.size.height));
        [bitmap drawInRect:NSMakeRect(0,0,preview.size.width,preview.size.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO hints:nil];
    }];
    [NSGraphicsContext restoreGraphicsState];
    [[preview representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[directory stringByAppendingPathComponent:[NSString stringWithFormat:@"preferences-page-%ld.png",(long)index]] atomically:YES];
    NSData *data=[NSJSONSerialization dataWithJSONObject:Results options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:[NSString stringWithUTF8String:raw] atomically:YES];
    if (getenv("SGOFF_LAYOUT_TEST")) {
        static const NSInteger sequence[]={0,1,2,3,0,1,3,2,0,1};
        if (++LayoutStep<sizeof(sequence)/sizeof(sequence[0])) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,600*NSEC_PER_MSEC),dispatch_get_main_queue(),^{InspectPage(sequence[LayoutStep]);});
    } else if (index+1<(NSInteger)toolbar.items.count) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,400*NSEC_PER_MSEC),dispatch_get_main_queue(),^{InspectPage(index+1);});
}
__attribute__((constructor)) static void BeginInspection(void) {
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    class_replaceMethod(NSApplication.class,sel_registerName("activateIgnoringOtherApps:"),(IMP)NoActivation,"v20@0:8B16");
    class_replaceMethod(NSApplication.class,sel_registerName("setActivationPolicy:"),(IMP)BackgroundPolicy,"B24@0:8q16");
    for (const char *selector : {"makeKeyAndOrderFront:","orderFront:","orderFrontRegardless"}) {
        Method method=class_getInstanceMethod(NSWindow.class,sel_registerName(selector));
        if (method) class_replaceMethod(NSWindow.class,sel_registerName(selector),(IMP)NoOrdering,method_getTypeEncoding(method));
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{InspectPage(0);});
}
