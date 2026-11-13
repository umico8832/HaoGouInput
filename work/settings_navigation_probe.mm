#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "settings_semantic_probe.h"

static id Object(id receiver,const char *name) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(name));
}
static void Require(BOOL ok,NSString *reason) {
    if (!ok) @throw [NSException exceptionWithName:@"SettingsNavigationFailure" reason:reason userInfo:nil];
}
static NSMutableDictionary *Report;
static NSMutableArray *Steps;
static id Controller;
static NSInteger PendingPage=-1;
static NSTimeInterval RequestDeadline;
static NSPopUpButton *FindThemeChoice(NSView *root) {
    if ([root isKindOfClass:NSPopUpButton.class] && [root.identifier isEqual:@"haogouCandidateTheme"]) return (NSPopUpButton *)root;
    for (NSView *child in root.subviews) {NSPopUpButton *found=FindThemeChoice(child);if (found) return found;}
    return nil;
}
static void SetTheme(id controller,NSString *appearance) {
    NSPopUpButton *choice=FindThemeChoice(Object(Object(controller,"commonViewViewController"),"view"));
    Require(choice!=nil,@"local theme control exists");
    [choice selectItemAtIndex:[appearance isEqual:NSAppearanceNameDarkAqua]?0:1];
    Require([choice sendAction:choice.action to:choice.target],@"real local theme action delivered");
    NSWindow *panel=Object(controller,"m_panel");
    Require([[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:appearance],@"theme action applies the requested appearance");
}
static NSUInteger BluePixels(NSImage *image) {
    NSBitmapImageRep *bitmap=[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];
    Require(bitmap!=nil,@"toolbar image can be inspected");
    NSUInteger count=0;
    for (NSInteger y=0;y<bitmap.pixelsHigh;y++) for (NSInteger x=0;x<bitmap.pixelsWide;x++) {
        NSColor *color=[[bitmap colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        if (color.alphaComponent>.2 && color.blueComponent>color.redComponent+.12 && color.blueComponent>color.greenComponent+.05) count++;
    }
    return count;
}
static NSView *FindViewer(NSView *root,NSString *label) {
    if ([root.accessibilityRole isEqual:NSAccessibilityButtonRole] && [root.accessibilityLabel isEqual:label]) return root;
    for (NSView *child in root.subviews) { NSView *found=FindViewer(child,label);if (found) return found; }
    return nil;
}
static NSView *FindPart(NSView *root,NSString *suffix) {
    if ([NSStringFromClass(root.class) hasSuffix:suffix]) return root;
    for (NSView *child in root.subviews) { NSView *found=FindPart(child,suffix);if (found) return found; }
    return nil;
}
static NSUInteger RenderedBluePixels(NSBitmapImageRep *bitmap,NSView *part,NSView *frame) {
    NSRect rect=[part convertRect:part.bounds toView:frame];
    CGFloat xScale=bitmap.pixelsWide/NSWidth(frame.bounds),yScale=bitmap.pixelsHigh/NSHeight(frame.bounds);
    CGFloat top=frame.isFlipped?NSMinY(rect)-NSMinY(frame.bounds):NSMaxY(frame.bounds)-NSMaxY(rect);
    NSUInteger count=0;
    for (NSInteger y=MAX(0,(NSInteger)floor(top*yScale));y<MIN(bitmap.pixelsHigh,(NSInteger)ceil((top+NSHeight(rect))*yScale));y++)
        for (NSInteger x=MAX(0,(NSInteger)floor((NSMinX(rect)-NSMinX(frame.bounds))*xScale));x<MIN(bitmap.pixelsWide,(NSInteger)ceil((NSMaxX(rect)-NSMinX(frame.bounds))*xScale));x++) {
            NSColor *color=[[bitmap colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            if (color.alphaComponent>.2 && color.blueComponent>color.redComponent+.12 && color.blueComponent>color.greenComponent+.05) count++;
        }
    return count;
}
static void CheckPageBackground(NSWindow *panel,NSBitmapImageRep *bitmap,NSView *frame,NSString *capture) {
    NSView *viewport=panel.contentView;
    NSString *appearance=[panel.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]];
    NSString *key=[NSString stringWithFormat:@"%@-%@",appearance,NSStringFromSize(viewport.bounds.size)];
    NSToolbar *toolbar=panel.toolbar;
    NSUInteger index=[toolbar.items indexOfObjectPassingTest:^BOOL(NSToolbarItem *item,NSUInteger position,BOOL *stop){return [item.itemIdentifier isEqual:toolbar.selectedItemIdentifier];}];
    NSMutableArray *samples=[NSMutableArray array];
    for (NSNumber *offset in @[@20,@60]) {
        NSPoint point=[viewport convertPoint:NSMakePoint(NSMinX(viewport.bounds)+8,NSMaxY(viewport.bounds)-offset.doubleValue) toView:frame];
        NSInteger x=(point.x-NSMinX(frame.bounds))*bitmap.pixelsWide/NSWidth(frame.bounds);
        CGFloat y=frame.isFlipped?point.y-NSMinY(frame.bounds):NSMaxY(frame.bounds)-point.y;
        NSColor *color=[[bitmap colorAtX:x y:y*bitmap.pixelsHigh/NSHeight(frame.bounds)] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        [samples addObject:@[@(color.redComponent),@(color.greenComponent),@(color.blueComponent),@(color.alphaComponent)]];
    }
    if (!Report[@"page_backgrounds"]) Report[@"page_backgrounds"]=[NSMutableDictionary dictionary];
    NSMutableDictionary *group=Report[@"page_backgrounds"][key];
    if (!group) {group=[NSMutableDictionary dictionary];Report[@"page_backgrounds"][key]=group;}
    group[@(index).stringValue]=samples;
    if (!Report[@"background_captures"]) Report[@"background_captures"]=[NSMutableArray array];
    NSView *document=[(NSScrollView *)viewport documentView];
    [Report[@"background_captures"] addObject:@{@"capture":capture,@"page":@(index),@"appearance":appearance,@"size":NSStringFromSize(viewport.bounds.size),@"samples":samples,@"document_class":NSStringFromClass(document.class)}];
    NSArray *common=group[@"1"];
    if (common) for (NSString *page in group) for (NSUInteger sample=0;sample<common.count;sample++) for (NSUInteger channel=0;channel<4;channel++)
        Require(fabs([group[page][sample][channel] doubleValue]-[common[sample][channel] doubleValue])<=2./255,
                [NSString stringWithFormat:@"page %@ background matches common page (%@, %@)",page,appearance,NSStringFromSize(viewport.bounds.size)]);
}
static void CaptureToolbar(NSWindow *panel,NSString *name) {
    NSView *frame=panel.contentView.superview;
    [frame layoutSubtreeIfNeeded];
    NSBitmapImageRep *bitmap=[frame bitmapImageRepForCachingDisplayInRect:frame.bounds];
    [panel.effectiveAppearance performAsCurrentDrawingAppearance:^{[frame cacheDisplayInRect:frame.bounds toBitmapImageRep:bitmap];}];
    NSString *directory=[[NSString stringWithUTF8String:getenv("HAOGOU_NAVIGATION_REPORT")] stringByDeletingLastPathComponent];
    Require([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[directory stringByAppendingPathComponent:[name stringByAppendingString:@".png"]] atomically:YES],@"toolbar rendering saved");
    NSToolbar *toolbar=panel.toolbar;
    NSMutableArray *items=[NSMutableArray array];
    for (NSToolbarItem *item in toolbar.items) {
        NSView *viewer=FindViewer(frame,item.label);
        NSView *icon=FindPart(viewer,@"ButtonImageView"),*label=FindPart(viewer,@"ToolbarItemViewerLabelView");
        Require(viewer && icon && label,@"native toolbar icon and label rendering regions exist");
        NSUInteger imageBlue=RenderedBluePixels(bitmap,icon,frame),textBlue=RenderedBluePixels(bitmap,label,frame);
        BOOL selected=[toolbar.selectedItemIdentifier isEqual:item.itemIdentifier];
        [items addObject:@{@"label":item.label,@"selected":@(selected),@"icon_blue_pixels":@(imageBlue),@"text_blue_pixels":@(textBlue)}];
        Require((imageBlue>2)==selected && (textBlue>2)==selected,[NSString stringWithFormat:@"rendered %@ icon and label both match selection (%lu/%lu blue pixels)",item.label,(unsigned long)imageBlue,(unsigned long)textBlue]);
    }
    if (!Report[@"rendered_toolbar_states"]) Report[@"rendered_toolbar_states"]=[NSMutableArray array];
    [Report[@"rendered_toolbar_states"] addObject:@{@"capture":name,@"items":items}];
    CheckPageBackground(panel,bitmap,frame,name);
}
static NSView *Document(NSWindow *panel) {
    Require([panel.contentView isKindOfClass:NSScrollView.class],@"settings keeps its scroll viewport");
    return [(NSScrollView *)panel.contentView documentView];
}
static void CheckPage(id controller,NSInteger index) {
    NSToolbar *toolbar=Object(controller,"m_toolbar");
    NSWindow *panel=Object(controller,"m_panel");
    Require([toolbar.selectedItemIdentifier isEqual:[toolbar.items[index] itemIdentifier]],@"selected toolbar item matches requested page");
    for (NSInteger itemIndex=0;itemIndex<4;itemIndex++) {
        NSUInteger blue=BluePixels(toolbar.items[itemIndex].image);
        Require((blue>2)==(itemIndex==index),[NSString stringWithFormat:@"toolbar icon %ld blue state matches selected page %ld (%lu blue pixels)",(long)itemIndex,(long)index,(unsigned long)blue]);
    }
    Require([toolbar.items[0].image.accessibilityDescription isEqual:@"字数统计"],@"statistics keeps its chart symbol");
    NSView *document=Document(panel);
    NSView *expected=index==1?Object(Object(controller,"commonViewViewController"),"view"):
        index==2?Object(controller,"m_viewkeyPress"):index==3?Object(controller,"m_viewadvance"):nil;
    Require(index==0?[document isKindOfClass:NSClassFromString(@"SGOfflineStatisticsView")]:document==expected,
            [NSString stringWithFormat:@"visible document matches page %ld",(long)index]);
    Require(document && !document.hidden && document.window==panel,@"requested document is attached and unhidden");
    Require(!panel.isVisible && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"navigation stays in background");
}
static void ClickPage(id controller,NSInteger index) {
    NSToolbar *toolbar=Object(controller,"m_toolbar");
    NSToolbarItem *item=toolbar.items[index];
    Require(item.action==sel_registerName("toolBarSwitch:") && item.target==controller,@"use the actual toolbar target and action");
    // AppKit selects the toolbar item before delivering its action.
    toolbar.selectedItemIdentifier=item.itemIdentifier;
    Require([NSApp sendAction:item.action to:item.target from:item],@"toolbar action delivered");
    CheckPage(controller,index);
}
static void RequestPage(id controller,NSInteger index,BOOL statisticsNotification) {
    NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
    Require([identifier hasSuffix:@".preferences"],@"isolated settings identity exists");
    NSString *prefix=[identifier substringToIndex:identifier.length-@".preferences".length];
    NSString *name=[prefix stringByAppendingString:statisticsNotification?@".openLocalStatistics":@".openLocalPreferences"];
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:name object:nil
        userInfo:@{@"tab":@(index),@"target":NSBundle.mainBundle.bundleIdentifier,@"request":NSUUID.UUID.UUIDString} deliverImmediately:YES];
    PendingPage=index;
    RequestDeadline=NSProcessInfo.processInfo.systemUptime+2;
}
static void WriteReport(void) {
    NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_NAVIGATION_REPORT")];
    [[NSJSONSerialization dataWithJSONObject:Report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
}
static void RunNextStep(void) {
    @try {
        if (PendingPage>=0) {
            NSToolbar *toolbar=Object(Controller,"m_toolbar");
            if (![toolbar.selectedItemIdentifier isEqual:[toolbar.items[PendingPage] itemIdentifier]] && NSProcessInfo.processInfo.systemUptime<RequestDeadline) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{RunNextStep();});
                return;
            }
            CheckPage(Controller,PendingPage);
            PendingPage=-1;
        }
        if (!Steps.count) {
            Report[@"stage"]=@"complete";
            Report[@"background_only"]=@YES;
            Report[@"passed"]=@YES;
            WriteReport();
            return;
        }
        void (^step)(void)=Steps.firstObject;
        [Steps removeObjectAtIndex:0];
        step();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{RunNextStep();});
    } @catch (NSException *exception) {
        Report[@"passed"]=@NO;
        Report[@"failure"]=exception.reason ?: @"exception";
        WriteReport();
    }
}
__attribute__((constructor)) static void VerifyNavigation(void) {
    SeedSettingsPage();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if (RunSemanticSettingsProbe("navigation")) return;
        Report=[NSMutableDictionary dictionary];
        Steps=[NSMutableArray array];
        @try {
            RequireLegacySettingsWindow();
            id controller=Object((id)NSClassFromString(@"SGOfflinePreferencesRuntime"),"currentController");
            Controller=controller;
            Require(controller!=nil,@"settings controller exists");
            NSWindow *panel=Object(controller,"m_panel");
            NSToolbar *toolbar=Object(controller,"m_toolbar");
            Require(toolbar.items.count==4,@"four local settings pages");
            NSInteger initial=strcmp(getenv("SGOFF_SETTINGS_TAB"),"0")==0?0:1;
            Report[@"stage"]=@"initial_page";
            CaptureToolbar(panel,[NSString stringWithFormat:@"toolbar-initial-%ld",(long)initial]);
            CheckPage(controller,initial);
            Report[@"initial_page"]=@(initial);
            Report[@"native_initial_page"]=@(((int(*)(id,SEL))objc_msgSend)((id)NSClassFromString(@"SGPreferenceController"),sel_registerName("currentTabIndex")));
            [Steps addObject:^{
                Report[@"stage"]=@"first_common_click";
                ClickPage(controller,1);
                Report[@"first_common_click"]=@YES;
                Report[@"stage"]=@"existing_window_statistics_request";
                RequestPage(controller,0,NO);
            }];
            [Steps addObject:^{
                ClickPage(controller,1);
                Report[@"existing_window_statistics_request"]=@YES;
                Report[@"stage"]=@"closed_window_statistics_request";
                [panel close];
                RequestPage(controller,0,YES);
            }];
            [Steps addObject:^{
                ClickPage(controller,1);
                Report[@"closed_window_statistics_request"]=@YES;
                Report[@"stage"]=@"application_reopen";
                [panel close];
                Require(((BOOL(*)(id,SEL,id,BOOL))objc_msgSend)(NSApp.delegate,sel_registerName("applicationShouldHandleReopen:hasVisibleWindows:"),NSApp,NO),@"application reopen handled");
                CheckPage(controller,0);
                ClickPage(controller,1);
                Report[@"application_reopen"]=@YES;
            }];
            for (NSInteger index=0;index<4;index++) {
                [Steps addObject:^{
                    Report[@"stage"]=@"native_refresh";
                    ClickPage(controller,index);
                    ((void(*)(id,SEL,int))objc_msgSend)(controller,sel_registerName("refreshTab:"),(int)index);
                }];
                [Steps addObject:^{CheckPage(controller,index);CaptureToolbar(panel,[NSString stringWithFormat:@"toolbar-refresh-%ld",(long)index]);}];
            }
            NSMutableArray *matrices=[NSMutableArray array];
            for (NSString *appearance in @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]) {
                for (NSValue *size in @[[NSValue valueWithSize:NSMakeSize(540,240)],[NSValue valueWithSize:NSMakeSize(760,430)]]) {
                    [Steps addObject:^{
                        Report[@"stage"]=@"page_transition_matrix";
                        SetTheme(controller,appearance);
                        [panel setContentSize:size.sizeValue];
                        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidEndLiveResizeNotification object:panel];
                    }];
                    for (NSInteger from=0;from<4;from++) for (NSInteger to=0;to<4;to++) {
                        [Steps addObject:^{ClickPage(controller,from);}];
                        [Steps addObject:^{
                            ClickPage(controller,to);
                            Require(NSEqualSizes(panel.contentView.bounds.size,size.sizeValue),@"toolbar navigation preserves manual window size");
                            if (from==3) CaptureToolbar(panel,[NSString stringWithFormat:@"toolbar-%@-%ld%@",appearance,(long)to,size.sizeValue.width==540?@"":@"-large"]);
                        }];
                    }
                    [matrices addObject:@{@"appearance":appearance,@"size":NSStringFromSize(size.sizeValue),@"transitions":@16}];
                }
            }
            Report[@"transition_matrices"]=matrices;
            for (NSString *appearance in @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]) {
                [Steps addObject:^{
                    Report[@"stage"]=@"theme_change_on_statistics";
                    ClickPage(controller,0);
                    SetTheme(controller,appearance);
                }];
                [Steps addObject:^{CheckPage(controller,0);CaptureToolbar(panel,[@"background-live-" stringByAppendingString:appearance]);}];
            }
            Report[@"icon_pixels_checked_with_label_selection"]=@YES;
        } @catch (NSException *exception) {
            Report[@"passed"]=@NO;
            Report[@"failure"]=exception.reason ?: @"exception";
            WriteReport();
            return;
        }
        RunNextStep();
    });
}
