#import <AppKit/AppKit.h>
#import "statistics_storage.h"
#import "ui_helpers.h"
#include <climits>

int main(int argc,const char **argv) {
    @autoreleasepool {
        if (argc!=2) return 64;
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSString *directory=[NSString stringWithUTF8String:argv[1]];
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path=[directory stringByAppendingPathComponent:@"statistics.plist"];
        NSDictionary *snapshot=@{@"total":@(LLONG_MAX),@"today":@123,@"day":@"2026-10-12",@"updated":NSDate.date};
        NSError *error=nil;
        BOOL saved=HaoGouSaveStatistics(snapshot,path,&error);
        BOOL roundTrip=saved && [[NSDictionary dictionaryWithContentsOfFile:path] isEqualToDictionary:snapshot];
        NSError *failure=nil;
        BOOL missingParent=!HaoGouSaveStatistics(snapshot,[directory stringByAppendingPathComponent:@"absent/statistics.plist"],&failure) && failure!=nil;
        NSString *blocked=[directory stringByAppendingPathComponent:@"blocked.plist"];
        [[NSFileManager defaultManager] createDirectoryAtPath:blocked withIntermediateDirectories:NO attributes:nil error:nil];
        failure=nil;
        BOOL blockedTarget=!HaoGouSaveStatistics(snapshot,blocked,&failure) && failure!=nil;
        BOOL previousIntact=[[NSDictionary dictionaryWithContentsOfFile:path] isEqualToDictionary:snapshot];

        NSTextField *field=[NSTextField labelWithString:@""];
        field.frame=NSMakeRect(0,0,214,52);
        NSNumberFormatter *format=[NSNumberFormatter new]; format.numberStyle=NSNumberFormatterDecimalStyle;
        NSString *digits=[format stringFromNumber:@(LLONG_MAX)];
        HaoGouFitNumber(field,digits);
        BOOL largeNumber=[field.stringValue isEqualToString:digits] && [digits sizeWithAttributes:@{NSFontAttributeName:field.font}].width<=210;
        HaoGouFitNumber(field,@"123");
        BOOL smallNumber=field.font.pointSize==40;

        BOOL screenBounds=YES;
        for (NSValue *value in @[[NSValue valueWithRect:NSMakeRect(0,0,800,600)], [NSValue valueWithRect:NSMakeRect(-1440,0,1440,900)]]) {
            NSRect available=value.rectValue;
            NSRect fitted=HaoGouConstrainedFrame(NSMakeRect(NSMaxX(available)-100,NSMinY(available)-200,540,750),available);
            screenBounds &= NSContainsRect(available,fitted) && fitted.size.width==540;
        }
        NSWindow *panel=[[NSWindow alloc] initWithContentRect:NSMakeRect(20,20,540,670) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        NSView *document=panel.contentView;
        NSButton *bottom=[[NSButton alloc] initWithFrame:NSMakeRect(400,12,120,30)];
        [document addSubview:bottom];
        HaoGouFitPanel(panel,NSMakeSize(540,670),NSMakeRect(0,0,800,600));
        BOOL scrollable=[panel.contentView isKindOfClass:NSScrollView.class];
        if (scrollable) {
            NSScrollView *scroll=(NSScrollView *)panel.contentView;
            [scroll.contentView scrollToPoint:NSZeroPoint];
            scrollable &= scroll.documentView==document && document.frame.size.height==670 && NSContainsRect(scroll.documentVisibleRect,bottom.frame);
        }
        HaoGouFitPanel(panel,NSMakeSize(540,670),NSMakeRect(0,0,1200,1200));
        BOOL expanded=panel.contentView==document && panel.contentView.bounds.size.height==670;
        NSDictionary *report=@{@"statistics_round_trip":@(roundTrip),@"missing_parent_failure_reported":@(missingParent),@"blocked_destination_failure_reported":@(blockedTarget),@"existing_statistics_intact":@(previousIntact),@"large_number_fits":@(largeNumber),@"small_number_font_restored":@(smallNumber),@"screen_bounds":@(screenBounds),@"small_screen_bottom_controls_accessible":@(scrollable),@"large_screen_document_restored":@(expanded)};
        NSData *json=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        [json writeToFile:[directory stringByAppendingPathComponent:@"summary.json"] atomically:YES];
        puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
        return roundTrip && missingParent && blockedTarget && previousIntact && largeNumber && smallNumber && screenBounds && scrollable && expanded ? 0 : 1;
    }
}
