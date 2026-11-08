#import "statistics_heatmap.h"
#import "statistics_storage.h"

@interface HaoGouStatisticsHeatmap (HoverProbe)
- (NSString *)hoveredDay;
- (NSRect)hoverTooltipRect;
@end

static void Require(BOOL value,NSString *message){if(!value)@throw [NSException exceptionWithName:@"HeatmapFailure" reason:message userInfo:nil];}
static NSDate *Date(NSString *text){NSDateFormatter *f=[NSDateFormatter new];f.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];f.calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];f.dateFormat=@"yyyy-MM-dd HH:mm";return [f dateFromString:text];}
static NSEvent *Move(HaoGouStatisticsHeatmap *view,NSPoint point){
    return [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:[view convertPoint:point toView:nil] modifierFlags:0 timestamp:0 windowNumber:view.window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0];
}
static void Hover(HaoGouStatisticsHeatmap *view,NSString *day){
    NSRect cell=[view rectangleForDay:day];
    [view mouseMoved:Move(view,NSMakePoint(NSMidX(cell),NSMidY(cell)))];
    Require([[view hoveredDay] isEqual:day],@"mouse coordinates select the correct day");
    Require(!NSIsEmptyRect([view hoverTooltipRect]) && NSContainsRect(view.visibleRect,[view hoverTooltipRect]),@"hover bubble is visible inside the viewport");
    Require(!NSIntersectsRect(cell,[view hoverTooltipRect]),@"hover bubble does not cover its target");
}
int main(int argc,const char **argv){@autoreleasepool{
    if(argc!=2)return 64;
    NSApplication *app=NSApplication.sharedApplication;[app setActivationPolicy:NSApplicationActivationPolicyProhibited];
    NSString *root=[NSString stringWithUTF8String:argv[1]];
    NSDictionary *session=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"session.json"]] options:0 error:nil];
    if(![session[@"ready"] boolValue] || ![session[@"namespace"] isEqual:root.lastPathComponent])return 65;
    NSMutableDictionary *report=[NSMutableDictionary dictionary];
    @try{
        NSWindow *window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,540,220) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        HaoGouStatisticsHeatmap *view=[[HaoGouStatisticsHeatmap alloc] initWithFrame:NSMakeRect(10,10,520,196)];[window.contentView addSubview:view];
        [view updateDaily:@{@"2026-10-01":@0,@"2026-10-02":@1234} installationDate:Date(@"2025-09-14 12:00") now:Date(@"2026-10-24 12:00")];
        Require(view.selectedYear==2026 && view.visibleDayCount==365,@"current year has 365 days");
        Require([[view tooltipForDay:@"2026-10-01"] containsString:@"0 字"],@"zero day tooltip");
        Require([[view tooltipForDay:@"2026-10-02"] containsString:@"1,234"],@"known count tooltip");
        Require([[view tooltipForDay:@"2026-09-01"] containsString:@"暂无记录"],@"missing day tooltip");
        Require([[view tooltipForDay:@"2026-12-01"] containsString:@"尚未到达"],@"future tooltip");
        report[@"daily_tooltips_and_unknown_zero_distinct"]=@YES;
        [view layoutSubtreeIfNeeded];[view updateTrackingAreas];
        Require(view.trackingAreas.count==1 && (view.trackingAreas.firstObject.options & NSTrackingMouseMoved) && (view.trackingAreas.firstObject.options & NSTrackingInVisibleRect),@"visible calendar tracks mouse movement");
        Hover(view,@"2026-10-02");
        Require([[view tooltipForDay:[view hoveredDay]] isEqual:@"2026年10月2日 · 输入 1,234 字"],@"hover shows date and count");
        Hover(view,@"2026-10-01");Hover(view,@"2026-09-01");Hover(view,@"2026-12-01");
        NSRect cell=[view rectangleForDay:@"2026-10-02"];
        [view mouseMoved:Move(view,NSMakePoint(NSMidX(cell),NSMaxY(cell)+1))];
        Require([view hoveredDay]==nil && NSIsEmptyRect([view hoverTooltipRect]),@"gap hides hover");
        [view mouseEntered:Move(view,NSMakePoint(NSMidX(cell),NSMidY(cell)))];
        Require([[view hoveredDay] isEqual:@"2026-10-02"],@"entering directly on a cell shows hover");
        [view mouseExited:nil];Require([view hoveredDay]==nil,@"leaving hides hover");
        Hover(view,@"2026-10-02");
        [view updateDaily:@{@"2026-10-01":@0,@"2026-10-02":@2345} installationDate:Date(@"2025-09-14 12:00") now:Date(@"2026-10-24 12:00")];
        [view layoutSubtreeIfNeeded];[view updateTrackingAreas];
        Require([[view hoveredDay] isEqual:@"2026-10-02"] && [[view tooltipForDay:[view hoveredDay]] containsString:@"2,345"],@"live statistics refresh updates hovered count");
        [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidResignActiveNotification object:app];
        Require([view hoveredDay]==nil,@"application deactivation hides hover");
        Hover(view,@"2026-10-02");
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidResignKeyNotification object:window];
        Require([view hoveredDay]==nil,@"window deactivation hides hover");
        report[@"mouse_enter_move_exit_refresh_and_deactivation"]=@YES;
        for(NSNumber *width in @[@340,@480,@540,@760]){
            view.frame=NSMakeRect(0,0,width.doubleValue,196);[view layoutSubtreeIfNeeded];
            [window setContentSize:NSMakeSize(width.doubleValue,220)];[view updateTrackingAreas];
            Require([view hoveredDay]==nil,@"resizing hides stale hover before a new mouse event");
            for(NSString *day in @[@"2026-01-01",@"2026-12-31",@"2026-06-15"])
                Require(NSContainsRect(view.bounds,[view rectangleForDay:day]),@"calendar cells inside resized view");
            NSCalendar *calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
            for(NSInteger day=0;day<365;day++)Hover(view,HaoGouStatisticsDayKey([calendar dateByAddingUnit:NSCalendarUnitDay value:day toDate:Date(@"2026-01-01 12:00") options:0]));
        }
        report[@"all_day_hover_hit_testing_at_four_widths"]=@YES;
        report[@"resized_calendar_bounds"]=@YES;
        [view updateDaily:@{@"2012-02-29":@30} installationDate:Date(@"2012-01-01 12:00") now:Date(@"2026-10-24 12:00")];
        [view.yearChoice selectItemWithTag:2012];[view.yearChoice sendAction:view.yearChoice.action to:view.yearChoice.target];[view layoutSubtreeIfNeeded];
        Require([view hoveredDay]==nil,@"switching year hides stale hover");
        Require(view.visibleDayCount==366,@"leap year contains every day");
        Require([view rectangleForDay:@"2012-01-01"].origin.y>[view rectangleForDay:@"2012-01-02"].origin.y,@"Sunday and Monday use correct rows");
        Require(NSContainsRect(view.bounds,[view rectangleForDay:@"2012-12-31"]),@"54-week calendar fits");
        [view updateDaily:@{@"2012-02-29":@31} installationDate:Date(@"2012-01-01 12:00") now:Date(@"2026-10-24 12:00")];
        Require(view.selectedYear==2012,@"refresh retains chosen year");
        report[@"leap_year_year_selection_and_refresh"]=@YES;
        for(NSString *zone in @[@"America/New_York",@"Asia/Shanghai"]){
            [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:zone]];
            [view updateDaily:@{} installationDate:Date(@"2024-01-01 12:00") now:Date(@"2024-12-31 12:00")];
            [view.yearChoice selectItemWithTag:2024];[view.yearChoice sendAction:view.yearChoice.action to:view.yearChoice.target];
            Require(view.visibleDayCount==366 && !NSEqualRects([view rectangleForDay:@"2024-03-10"],NSZeroRect) && !NSEqualRects([view rectangleForDay:@"2024-11-03"],NSZeroRect),@"DST calendar dates retained");
        }
        report[@"daylight_saving_calendar"]=@YES;
        [NSTimeZone resetSystemTimeZone];
        for(NSAppearanceName name in @[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]){
            view.appearance=[NSAppearance appearanceNamed:name];[view layoutSubtreeIfNeeded];
            Hover(view,@"2024-03-10");
            NSBitmapImageRep *bitmap=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
            [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
            Require(bitmap.pixelsWide>0,@"theme renders into bitmap");
        }
        report[@"light_and_dark_rendered"]=@YES;
        NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,400,90)];
        [view removeFromSuperview];Require([view hoveredDay]==nil,@"detaching hides hover");
        [window.contentView addSubview:scroll];scroll.documentView=view;
        [view layoutSubtreeIfNeeded];[view updateTrackingAreas];
        Hover(view,@"2024-01-01");
        [scroll.contentView scrollToPoint:NSMakePoint(0,80)];[view updateTrackingAreas];
        Require([view hoveredDay]==nil,@"scrolling clears a previously visible hover");
        NSRect clippedCell=[view rectangleForDay:@"2024-01-01"];
        [view mouseMoved:Move(view,NSMakePoint(NSMidX(clippedCell),NSMidY(clippedCell)))];
        Require([view hoveredDay]==nil,@"scrolled-out cells cannot show hover");
        report[@"clipped_cells_and_detachment"]=@YES;
        Require(!window.isVisible && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid(),@"tests stay in background");
        report[@"background_only"]=@YES;report[@"passed"]=@YES;
    }@catch(NSException *e){report[@"passed"]=@NO;report[@"failure"]=e.reason;}
    NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:[root stringByAppendingPathComponent:@"statistics-heatmap.json"] atomically:YES];
    puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);return [report[@"passed"] boolValue]?0:1;
}}
