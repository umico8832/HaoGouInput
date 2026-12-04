#import "input_core_adapter.h"

@interface NSObject (HTNativeStatistics)
+ (NSInteger)totalInput;
+ (NSInteger)wordCountByDay:(long)timestamp;
+ (id)sharedConversionEngine;
- (id)pyEngine;
- (BOOL)addInputWord:(NSString *)word;
@end

static NSDictionary *EngineCounts(void) {
    Class stats = NSClassFromString(@"SGEngineStats");
    NSInteger total = [stats totalInput];
    NSInteger today = [stats wordCountByDay:(long)NSDate.date.timeIntervalSince1970];
    return @{@"today": @(today), @"total": @(total)};
}

__attribute__((constructor)) static void MeasureBackupStatistics(void) {
    NSString *host = NSBundle.mainBundle.bundleIdentifier;
    if (!host || [host rangeOfString:@"^dev\\.ht[0-9]{3}t\\.inputmethod$" options:NSRegularExpressionSearch].location == NSNotFound) _exit(65);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSString *warmup = getenv("HAOGOU_BACKUP_STATS_SEED") ? @"用于建立打字速度纪录的隔离统计测试短语" : @"";
        NSDictionary *before = EngineCounts();
        HaoGouInputCore *core = [HaoGouInputCore attachWithError:nil];
        id py = [[NSClassFromString(@"ConversionEngine") sharedConversionEngine] pyEngine];
        BOOL composed = [core resetWithError:nil] && [core appendInput:@"meiguo" error:nil];
        NSString *word = composed ? [core selectCandidateAtIndex:0 error:nil] : nil;
        BOOL selected = [word isEqualToString:@"美国"] && [core learnSelectionWithError:nil];
        NSString *zone = [NSProcessInfo.processInfo.environment[@"HAOGOU_BACKUP_STATS_PROFILE"] stringByAppendingPathComponent:@"UsrZone.dat"];
        NSData *persisted = nil;
        if (selected) {
            // 首次输入可能触发上次遗留的自动保存，先用不增加字数的标点消耗这次保存。
            [py addInputWord:@"。"];
            if (warmup.length) [py addInputWord:warmup];
            persisted = [NSData dataWithContentsOfFile:zone];
            [py addInputWord:word];
            [py addInputWord:@"。"];
        }
        NSDictionary *after = EngineCounts();
        NSInteger delta = (NSInteger)(warmup.length + word.length);
        BOOL incremented = [after[@"today"] integerValue] == [before[@"today"] integerValue] + delta &&
                           [after[@"total"] integerValue] == [before[@"total"] integerValue] + delta;
        BOOL pending = persisted && [persisted isEqualToData:[NSData dataWithContentsOfFile:zone]];
        NSDictionary *result = @{@"passed": @(selected && incremented), @"before": before, @"after": after, @"pending": @(pending)};
        NSString *path = NSProcessInfo.processInfo.environment[@"HAOGOU_BACKUP_STATS_REPORT"];
        [[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] writeToFile:path atomically:YES];
    });
}
