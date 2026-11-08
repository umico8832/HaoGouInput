#import <AppKit/AppKit.h>
CGFloat HaoGouStatisticsHeatmapHeight(CGFloat width);

@interface HaoGouStatisticsHeatmap : NSView
@property(readonly) NSInteger selectedYear;
@property(readonly) NSUInteger visibleDayCount;
@property(readonly) NSPopUpButton *yearChoice;
- (void)updateDaily:(NSDictionary *)daily installationDate:(NSDate *)installed now:(NSDate *)now;
- (NSString *)tooltipForDay:(NSString *)day;
- (NSRect)rectangleForDay:(NSString *)day;
@end
