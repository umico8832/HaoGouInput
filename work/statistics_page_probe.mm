#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "statistics_storage.h"
#import "statistics_heatmap.h"
#import "settings_ui_bridge.h"
#import "settings_semantic_probe.h"

@interface HaoGouStatisticsHeatmap (HoverPageProbe)
- (NSString *)hoveredDay;
- (NSRect)hoverTooltipRect;
@end

static id Object(id object,const char *name){return ((id(*)(id,SEL))objc_msgSend)(object,sel_registerName(name));}
static void Require(BOOL ok,NSString *reason){if(!ok)@throw [NSException exceptionWithName:@"StatisticsPageFailure" reason:reason userInfo:nil];}
static HaoGouStatisticsHeatmap *Chart(NSView *view){if([view isKindOfClass:HaoGouStatisticsHeatmap.class])return (HaoGouStatisticsHeatmap *)view;for(NSView *child in view.subviews){HaoGouStatisticsHeatmap *chart=Chart(child);if(chart)return chart;}return nil;}
__attribute__((constructor)) static void TestPage(void){
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        NSString *root=[NSString stringWithUTF8String:getenv("HAOGOU_STATISTICS_PAGE_ROOT")];
        if(![root.lastPathComponent hasPrefix:@"HT"] || ![NSBundle.mainBundle.bundleIdentifier hasPrefix:[@"dev." stringByAppendingString:root.lastPathComponent.lowercaseString]])_exit(65);
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try{
            id controller=Object((id)NSClassFromString(@"SGOfflinePreferencesRuntime"),"currentController");
            NSWindow *panel=Object(controller,"m_panel");
            BOOL newInterface=![NSProcessInfo.processInfo.environment[@"HAOGOU_NEW_SETTINGS"] isEqual:@"0"];
            id<HaoGouSettingsBackend> backend=HaoGouSettingsBackendShared();
            if(newInterface){
                panel=nil;
                for(NSWindow *window in NSApp.windows)if([window.identifier isEqual:@"HaoGouSettingsUI"])panel=window;
                Require(panel && [panel.title isEqual:@"输入统计"],@"new statistics page selected without fallback");
            }
            report[@"interface"]=newInterface?@"new":@"legacy";
            id config=Object((id)NSClassFromString(@"SGInputConfig"),"sharedInstance");
            NSString *path=[Object(config,"preferencefilePath") stringByDeletingLastPathComponent];
            NSString *snapshot=[path stringByAppendingPathComponent:@"LocalInputStatistics.plist"];
            NSCalendar *calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
            NSDate *now=NSDate.date,*installed=[calendar dateByAddingUnit:NSCalendarUnitMonth value:-3 toDate:now options:0];
            NSMutableDictionary *daily=[NSMutableDictionary dictionary];
            for(NSInteger i=0;i<65;i++)if(i%8!=0){NSDate *day=[calendar dateByAddingUnit:NSCalendarUnitDay value:-i toDate:now options:0];daily[HaoGouStatisticsDayKey(day)]=@((i*127)%3100);}
            for(NSInteger years=1;years<=4;years++)daily[HaoGouStatisticsDayKey([calendar dateByAddingUnit:NSCalendarUnitYear value:-years toDate:now options:0])]=@100;
            daily[HaoGouStatisticsDayKey(now)]=@426;
            Require(HaoGouSaveStatistics(@{@"total":@18572,@"today":@426,@"day":HaoGouStatisticsDayKey(now),@"updated":now},snapshot,nil),@"synthetic totals ready");
            Require(HaoGouSaveStatistics(@{@"schema":@2,@"daily":daily,@"installedAt":installed},HaoGouStatisticsHistoryPath(snapshot),nil),@"synthetic history ready");
            if(!newInterface){
                NSToolbar *toolbar=Object(controller,"m_toolbar");toolbar.selectedItemIdentifier=[toolbar.items[0] itemIdentifier];
                ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),0);
            }
            if(newInterface){
                [backend refreshStatistics];
                NSDictionary *values=[backend statisticsSnapshot];
                Require([values[@"today"] isEqual:@426] && [values[@"total"] isEqual:@18572],@"snapshot exposes synthetic totals");
                Require([values[@"daily"] isEqual:daily] && [values[@"installedAt"] isEqual:installed],@"snapshot exposes history and installation date");
                Require(![values[@"saveFailed"] boolValue],@"snapshot starts without a save failure");
                Require(HaoGouSaveStatistics(@{@"total":@18572,@"today":@42,@"day":HaoGouStatisticsDayKey(now),@"updated":now},snapshot,nil),@"lower current snapshot fixture ready");
                Require([[backend statisticsSnapshot][@"daily"][HaoGouStatisticsDayKey(now)] isEqual:@426],@"snapshot preserves historical daily maximum");
                Require(HaoGouSaveStatistics(@{@"total":@18572,@"today":@500,@"day":HaoGouStatisticsDayKey(now),@"updated":now},snapshot,nil),@"higher current snapshot fixture ready");
                Require([[backend statisticsSnapshot][@"daily"][HaoGouStatisticsDayKey(now)] isEqual:@500],@"snapshot includes newer higher count");
                Require(HaoGouSaveStatistics(@{@"total":@18572,@"today":@426,@"day":HaoGouStatisticsDayKey(now),@"updated":now},snapshot,nil),@"page fixture restored");
                Require(RunSemanticSettingsProbe("statistics"),@"SwiftUI statistics probe enabled");
                return;
            }
            NSView *document=[(NSScrollView *)panel.contentView documentView];
            Require(document.window==panel,@"statistics document is attached to the tested window");
            ((void(*)(id,SEL))objc_msgSend)(document,sel_registerName("refresh"));
            Require(Chart(document)!=nil,@"heatmap attached to statistics page");
            Require(HaoGouSaveStatistics(@{@"total":@18572,@"today":@42,@"day":HaoGouStatisticsDayKey(now),@"updated":now},snapshot,nil),@"lower current snapshot fixture ready");
            ((void(*)(id,SEL))objc_msgSend)(document,sel_registerName("refresh"));
            Require([[Chart(document) tooltipForDay:HaoGouStatisticsDayKey(now)] containsString:@"426"],@"heatmap preserves the observed daily maximum");
            Require(HaoGouSaveStatistics(@{@"total":@18572,@"today":@500,@"day":HaoGouStatisticsDayKey(now),@"updated":now},snapshot,nil),@"higher current snapshot fixture ready");
            ((void(*)(id,SEL))objc_msgSend)(document,sel_registerName("refresh"));
            Require([[Chart(document) tooltipForDay:HaoGouStatisticsDayKey(now)] containsString:@"500"],@"heatmap includes newer higher snapshot before history refresh");
            Require(HaoGouSaveStatistics(@{@"total":@18572,@"today":@426,@"day":HaoGouStatisticsDayKey(now),@"updated":now},snapshot,nil),@"page fixture restored");
            ((void(*)(id,SEL))objc_msgSend)(document,sel_registerName("refresh"));
            report[@"daily_maximum_preserved_across_snapshot_refresh"]=@YES;
            NSArray *sizes=@[[NSValue valueWithSize:NSMakeSize(540,240)],[NSValue valueWithSize:NSMakeSize(760,430)]];
            for(NSValue *size in sizes){
                [panel setContentSize:size.sizeValue];[[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidEndLiveResizeNotification object:panel];
                document=[(NSScrollView *)panel.contentView documentView];[document layoutSubtreeIfNeeded];
                for(NSView *child in document.subviews)if(!child.hidden)Require(NSContainsRect(document.bounds,child.frame),@"statistics controls inside scroll document");
                CGFloat minimum=216+HaoGouStatisticsHeatmapHeight(document.frame.size.width-56);
                Require(document.frame.size.height>=minimum-1,@"small viewport preserves full chart document");
                Require(document.window==panel && document.frame.size.width>0,@"resized statistics document stays attached");
            }
            report[@"scrolling_and_resizing"]=@YES;
            [panel setContentSize:NSMakeSize(540,376)];[[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidEndLiveResizeNotification object:panel];
            document=[(NSScrollView *)panel.contentView documentView];[document layoutSubtreeIfNeeded];
            for(NSString *mode in @[@"light",@"dark"]){
                panel.appearance=[NSAppearance appearanceNamed:[mode isEqual:@"dark"]?NSAppearanceNameDarkAqua:NSAppearanceNameAqua];
                [document setNeedsDisplay:YES];
                NSBitmapImageRep *image=[document bitmapImageRepForCachingDisplayInRect:document.bounds];
                [panel.effectiveAppearance performAsCurrentDrawingAppearance:^{
                    [document cacheDisplayInRect:document.bounds toBitmapImageRep:image];
                }];
                [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[root stringByAppendingPathComponent:[NSString stringWithFormat:@"statistics-%@-page-%@.png",report[@"interface"],mode]] atomically:YES];
                HaoGouStatisticsHeatmap *chart=Chart(document);[chart updateTrackingAreas];
                NSRect cell=[chart rectangleForDay:HaoGouStatisticsDayKey(now)];
                NSPoint location=[chart convertPoint:NSMakePoint(NSMidX(cell),NSMidY(cell)) toView:nil];
                [chart mouseMoved:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:location modifierFlags:0 timestamp:0 windowNumber:panel.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0]];
                Require([[chart hoveredDay] isEqual:HaoGouStatisticsDayKey(now)] && !NSIsEmptyRect([chart hoverTooltipRect]),@"full settings page displays hovered day");
                Require([[chart tooltipForDay:[chart hoveredDay]] containsString:@"输入 426 字"],@"full settings hover displays synthetic count");
                [panel.effectiveAppearance performAsCurrentDrawingAppearance:^{[document cacheDisplayInRect:document.bounds toBitmapImageRep:image];}];
                [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[root stringByAppendingPathComponent:[NSString stringWithFormat:@"statistics-%@-hover-%@.png",report[@"interface"],mode]] atomically:YES];
                [chart mouseExited:nil];Require([chart hoveredDay]==nil,@"full settings hover clears on exit");
            }
            report[@"hover_events_and_light_dark_bubbles"]=@YES;
            for(NSView *child in document.subviews)if([child isKindOfClass:NSTextField.class]){
                NSString *text=[(NSTextField *)child stringValue];Require(![text containsString:@"沿用输入法"] && ![text containsString:@"最近更新"],@"obsolete captions removed");
            }
            Require(!panel.isVisible && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"capture remains in background");
            report[@"full_page_light_and_dark"]=@YES;report[@"obsolete_captions_removed"]=@YES;report[@"background_only"]=@YES;report[@"passed"]=@YES;
        }@catch(NSException *e){report[@"passed"]=@NO;report[@"failure"]=e.reason;}
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[root stringByAppendingPathComponent:@"statistics-page.json"] atomically:YES];
    });
}
