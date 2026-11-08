#import "statistics_heatmap.h"
#import "statistics_storage.h"
CGFloat HaoGouStatisticsHeatmapHeight(CGFloat width) {return 56+7*(MAX(1,MIN(12,(width-26)/53-2))+3)+30;}

@implementation HaoGouStatisticsHeatmap {
    NSDictionary *_daily;
    NSDate *_installed,*_now;
    NSArray<NSDictionary *> *_cells;
    NSDictionary<NSString *,NSDictionary *> *_cellByDay;
    NSCalendar *_calendar;
    NSDateFormatter *_dayFormat;
    NSInteger _columns;
    CGFloat _step,_box;
    NSPopUpButton *_yearChoice;
    NSTrackingArea *_hoverTracking;
    NSString *_hoveredDay;
    NSRect _trackingVisibleRect;
}
- (BOOL)isFlipped {return YES;}
- (instancetype)initWithFrame:(NSRect)frame {
    self=[super initWithFrame:frame];
    if(self){
        _calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        _dayFormat=[NSDateFormatter new];_dayFormat.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        _dayFormat.calendar=_calendar;_dayFormat.dateFormat=@"yyyy-MM-dd";
        _yearChoice=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        _yearChoice.target=self;_yearChoice.action=@selector(changeYear:);_yearChoice.identifier=@"haogouStatisticsYear";
        _yearChoice.accessibilityLabel=@"查看年份";[self addSubview:_yearChoice];
        self.accessibilityLabel=@"每日输入活动";
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clearHoverForNotification:) name:NSApplicationDidResignActiveNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clearHoverForNotification:) name:NSWindowDidResignKeyNotification object:nil];
        [self updateDaily:@{} installationDate:nil now:NSDate.date];
    }
    return self;
}
- (NSPopUpButton *)yearChoice {return _yearChoice;}
- (NSInteger)selectedYear {return _yearChoice.selectedItem.tag;}
- (NSUInteger)visibleDayCount {return _cells.count;}
- (NSString *)hoveredDay {return _hoveredDay;}
- (void)dealloc {[NSNotificationCenter.defaultCenter removeObserver:self];}
- (void)clearHover {
    if(_hoveredDay){_hoveredDay=nil;self.needsDisplay=YES;}
}
- (void)clearHoverForNotification:(NSNotification *)notification {
    if(![notification.name isEqual:NSWindowDidResignKeyNotification] || notification.object==self.window)[self clearHover];
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    [self clearHover];
    [super viewWillMoveToWindow:window];
}
- (void)viewDidHide {[super viewDidHide];[self clearHover];}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if(!_hoverTracking){
        _hoverTracking=[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited|NSTrackingMouseMoved|NSTrackingActiveInActiveApp|NSTrackingInVisibleRect owner:self userInfo:nil];
        [self addTrackingArea:_hoverTracking];
    }
    if(!NSEqualRects(_trackingVisibleRect,self.visibleRect))[self clearHover];
    _trackingVisibleRect=self.visibleRect;
}
- (void)mouseEntered:(NSEvent *)event {[self mouseMoved:event];}
- (void)mouseExited:(NSEvent *)event {[self clearHover];}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint point=[self convertPoint:event.locationInWindow fromView:nil];
    NSString *day=nil;
    if(NSPointInRect(point,self.visibleRect))for(NSDictionary *cell in _cells){
        if(NSPointInRect(point,[self rectangleForDay:cell[@"day"]])){day=cell[@"day"];break;}
    }
    if(!(_hoveredDay==day || [_hoveredDay isEqual:day])){_hoveredDay=[day copy];self.needsDisplay=YES;}
}
- (void)updateDaily:(NSDictionary *)daily installationDate:(NSDate *)installed now:(NSDate *)now {
    NSString *oldDay=_now?[_dayFormat stringFromDate:_now]:nil;
    _calendar.timeZone=NSTimeZone.localTimeZone;_dayFormat.timeZone=_calendar.timeZone;
    BOOL changed=![_daily isEqual:daily] || !(_installed==installed || [_installed isEqual:installed]) || ![oldDay isEqual:[_dayFormat stringFromDate:now]];
    _daily=[daily isKindOfClass:NSDictionary.class]?[daily copy]:@{};_installed=installed;_now=now;
    NSInteger current=[_calendar component:NSCalendarUnitYear fromDate:now],earliest=current;
    if(installed)earliest=MIN(earliest,[_calendar component:NSCalendarUnitYear fromDate:installed]);
    for(NSString *day in _daily)if(HaoGouStatisticsValidDay(day))earliest=MIN(earliest,[[day substringToIndex:4] integerValue]);
    earliest=MAX(current-100,earliest);
    NSInteger selected=self.selectedYear;
    BOOL yearsChanged=_yearChoice.numberOfItems!=current-earliest+1 || _yearChoice.lastItem.tag!=earliest;
    if(yearsChanged){
        [_yearChoice removeAllItems];
        for(NSInteger year=current;year>=earliest;year--){[_yearChoice addItemWithTitle:[NSString stringWithFormat:@"%ld 年",(long)year]];_yearChoice.lastItem.tag=year;}
        if(selected>=earliest && selected<=current)[_yearChoice selectItemWithTag:selected];
    }
    if(changed || yearsChanged || !_cells)[self rebuild];
}
- (void)changeYear:(id)sender {[self clearHover];[self rebuild];}
- (void)rebuild {
    NSDateComponents *parts=[NSDateComponents new];parts.year=self.selectedYear;parts.month=1;parts.day=1;parts.hour=12;
    NSDate *first=[_calendar dateFromComponents:parts];
    NSInteger offset=([_calendar component:NSCalendarUnitWeekday fromDate:first]+5)%7;
    NSInteger days=[_calendar rangeOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitYear forDate:first].length;
    _columns=(offset+days+6)/7;
    NSMutableArray *cells=[NSMutableArray array];
    for(NSInteger i=0;i<days;i++){
        NSDate *date=[_calendar dateByAddingUnit:NSCalendarUnitDay value:i toDate:first options:0];
        [cells addObject:@{@"day":[_dayFormat stringFromDate:date],@"column":@((offset+i)/7),@"row":@((offset+i)%7),@"month":@([_calendar component:NSCalendarUnitMonth fromDate:date]),@"first":@([_calendar component:NSCalendarUnitDay fromDate:date]==1)}];
    }
    NSMutableDictionary *lookup=[NSMutableDictionary dictionary];
    for(NSDictionary *cell in cells)lookup[cell[@"day"]]=cell;
    _cells=cells;_cellByDay=lookup;self.needsLayout=YES;self.needsDisplay=YES;
}
- (NSRect)rectangleForDay:(NSString *)day {
    NSDictionary *cell=_cellByDay[day];
    return cell?NSMakeRect(26+[cell[@"column"] integerValue]*_step,56+[cell[@"row"] integerValue]*(_box+3),_box,_box):NSZeroRect;
}
- (void)layout {
    [super layout];
    _yearChoice.frame=NSMakeRect(MAX(0,self.bounds.size.width-96),-1,96,25);
    CGFloat step=MAX(1,(self.bounds.size.width-26)/MAX(1,_columns)),box=MAX(1,MIN(12,step-2));
    if(step!=_step || box!=_box)[self clearHover];
    _step=step;_box=box;
}
- (NSString *)tooltipForDay:(NSString *)day {
    NSString *today=[_dayFormat stringFromDate:_now];
    NSArray *parts=[day componentsSeparatedByString:@"-"];
    NSString *date=parts.count==3?[NSString stringWithFormat:@"%@年%ld月%ld日",parts[0],(long)[parts[1] integerValue],(long)[parts[2] integerValue]]:day;
    if([day compare:today]==NSOrderedDescending)return [date stringByAppendingString:@" · 尚未到达"];
    NSNumber *count=_daily[day];
    if([count isKindOfClass:NSNumber.class])return [NSString stringWithFormat:@"%@ · 输入 %@ 字",date,[NSNumberFormatter localizedStringFromNumber:count numberStyle:NSNumberFormatterDecimalStyle]];
    return [date stringByAppendingString:@" · 暂无记录"];
}
- (NSDictionary *)hoverTextAttributes {
    return @{NSFontAttributeName:[NSFont systemFontOfSize:12],NSForegroundColorAttributeName:NSColor.labelColor};
}
- (NSRect)hoverTooltipRect {
    if(!_hoveredDay || !_cellByDay[_hoveredDay])return NSZeroRect;
    NSRect cell=[self rectangleForDay:_hoveredDay],visible=self.visibleRect;
    if(!NSContainsRect(visible,cell))return NSZeroRect;
    NSSize text=[[self tooltipForDay:_hoveredDay] sizeWithAttributes:[self hoverTextAttributes]];
    CGFloat width=MIN(ceil(text.width)+16,visible.size.width),height=ceil(text.height)+10;
    CGFloat x=MAX(NSMinX(visible),MIN(NSMidX(cell)-width/2,NSMaxX(visible)-width));
    CGFloat y=NSMinY(cell)-height-5;
    if(y<NSMinY(visible))y=NSMaxY(cell)+5;
    if(y+height>NSMaxY(visible))return NSZeroRect;
    return NSMakeRect(x,y,width,height);
}
- (NSColor *)colorForCount:(NSNumber *)count dark:(BOOL)dark maximum:(double)maximum {
    if(!count)return dark?[NSColor colorWithWhite:.25 alpha:1]:[NSColor colorWithWhite:.82 alpha:1];
    if(count.doubleValue==0)return dark?[NSColor colorWithWhite:.22 alpha:1]:[NSColor colorWithWhite:.91 alpha:1];
    double value=count.doubleValue/MAX(1,maximum);
    NSInteger level=value>.75?3:value>.4?2:value>.15?1:0;
    const CGFloat darkColors[4][3]={{.02,.24,.42},{.02,.38,.65},{.02,.53,.90},{.35,.70,1}};
    const CGFloat lightColors[4][3]={{.76,.87,1},{.43,.68,1},{.12,.48,.87},{.02,.29,.64}};
    const CGFloat (*colors)[3]=dark?darkColors:lightColors;
    return [NSColor colorWithRed:colors[level][0] green:colors[level][1] blue:colors[level][2] alpha:1];
}
- (void)drawRect:(NSRect)dirty {
    BOOL dark=[[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
    NSDictionary *small=@{NSFontAttributeName:[NSFont systemFontOfSize:10],NSForegroundColorAttributeName:NSColor.secondaryLabelColor};
    [@"输入活动" drawAtPoint:NSMakePoint(0,2) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:15 weight:NSFontWeightSemibold],NSForegroundColorAttributeName:NSColor.labelColor}];
    double maximum=1;NSString *today=[_dayFormat stringFromDate:_now];
    for(NSDictionary *cell in _cells)if([cell[@"day"] compare:today]!=NSOrderedDescending)maximum=MAX(maximum,[_daily[cell[@"day"]] doubleValue]);
    for(NSDictionary *cell in _cells){
        NSString *day=cell[@"day"];NSNumber *count=[day compare:today]==NSOrderedDescending?nil:_daily[day];
        NSRect rectangle=[self rectangleForDay:day];
        NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:rectangle xRadius:MIN(2,_box/4) yRadius:MIN(2,_box/4)];
        [[self colorForCount:count dark:dark maximum:maximum] set];
        if(count)[shape fill];else {shape.lineWidth=.7;[shape stroke];}
        if([cell[@"first"] boolValue])[[NSString stringWithFormat:@"%@月",cell[@"month"]] drawAtPoint:NSMakePoint(MIN(rectangle.origin.x,self.bounds.size.width-25),35) withAttributes:small];
    }
    for(NSDictionary *row in @[@{@"r":@0,@"s":@"一"},@{@"r":@2,@"s":@"三"},@{@"r":@6,@"s":@"日"}])
        [row[@"s"] drawAtPoint:NSMakePoint(1,54+[row[@"r"] integerValue]*(_box+3)) withAttributes:small];
    CGFloat y=56+7*(_box+3)+12;
    [@"少" drawAtPoint:NSMakePoint(0,y-1) withAttributes:small];
    for(NSInteger level=0;level<5;level++){
        NSNumber *count=level==0?@0:@(level*25);
        [[self colorForCount:count dark:dark maximum:100] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(20+level*14,y,10,10) xRadius:2 yRadius:2] fill];
    }
    [@"多" drawAtPoint:NSMakePoint(94,y-1) withAttributes:small];
    [@"空心：暂无记录" drawAtPoint:NSMakePoint(MAX(125,self.bounds.size.width-90),y-1) withAttributes:small];
    NSRect tooltip=[self hoverTooltipRect];
    if(!NSIsEmptyRect(tooltip)){
        NSBezierPath *bubble=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(tooltip,.5,.5) xRadius:4 yRadius:4];
        [NSColor.windowBackgroundColor setFill];[bubble fill];
        [NSColor.separatorColor setStroke];bubble.lineWidth=1;[bubble stroke];
        [[self tooltipForDay:_hoveredDay] drawInRect:NSInsetRect(tooltip,8,5) withAttributes:[self hoverTextAttributes]];
    }
}
- (void)viewDidChangeEffectiveAppearance {[super viewDidChangeEffectiveAppearance];self.needsDisplay=YES;}
@end
