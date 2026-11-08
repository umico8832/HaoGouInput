#import <Foundation/Foundation.h>

BOOL HaoGouSaveStatistics(NSDictionary *snapshot, NSString *path, NSError **error);
NSString *HaoGouStatisticsDayKey(NSDate *date);
BOOL HaoGouStatisticsValidDay(NSString *day);
NSString *HaoGouStatisticsHistoryPath(NSString *snapshotPath);

@interface HaoGouStatisticsWriter : NSObject
// Completion runs on the storage queue; native input engine calls must stay on the main thread.
- (instancetype)initWithCompletion:(void (^)(BOOL saved))completion;
- (void)enqueueSnapshot:(NSDictionary *)snapshot toPath:(NSString *)path;
- (BOOL)waitUntilIdleBeforeDate:(NSDate *)deadline;
@end
