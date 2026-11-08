#import "statistics_storage.h"
#import <objc/runtime.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

static IMP OriginalWrite;
static NSCondition *Gate;
static NSString *Target;
static BOOL BlockNext,Entered,Released,WriteOnMain,FixtureWrite;
static NSUInteger Writes,Successes,Failures;

static void Require(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:@"StatisticsWriterFailure" reason:reason userInfo:nil];
}
static BOOL WriteWithDelay(id data,SEL selector,NSString *path,NSUInteger options,NSError **error) {
    if (!FixtureWrite && [path isEqualToString:Target]) {
        [Gate lock];
        Writes++;
        WriteOnMain |= NSThread.isMainThread;
        if (BlockNext) {
            BlockNext=NO;Entered=YES;
            while (!Released) [Gate wait];
        }
        [Gate unlock];
    }
    return ((BOOL(*)(id,SEL,id,NSUInteger,NSError **))OriginalWrite)(data,selector,path,options,error);
}
static NSDictionary *Snapshot(NSInteger total,NSString *day) {
    return @{@"total":@(total),@"today":@12,@"day":day,@"updated":NSDate.date};
}
static BOOL Started(void) {
    [Gate lock];BOOL value=Entered;[Gate unlock];return value;
}
static void Drain(HaoGouStatisticsWriter *writer) {
    Require([writer waitUntilIdleBeforeDate:[NSDate dateWithTimeIntervalSinceNow:3]],@"storage drains before its deadline");
}
static void VerifyReadFailures(NSString *directory,NSMutableDictionary *report) {
    NSDate *installed=[NSDate dateWithTimeIntervalSince1970:1600000000];
    NSDictionary *history=@{@"schema":@2,@"installedAt":installed,@"daily":@{@"2026-10-01":@100}};
    NSUInteger cases=0;
    for (NSString *kind in @[@"unreadable",@"malformed",@"non_dictionary",@"invalid_fields"]) {
        for (NSNumber *isHistory in @[@NO,@YES]) {
            Target=[directory stringByAppendingPathComponent:[NSString stringWithFormat:@"read-failure-%@-%@.plist",kind,isHistory]];
            NSString *historyPath=HaoGouStatisticsHistoryPath(Target);
            FixtureWrite=YES;
            Require(HaoGouSaveStatistics(Snapshot(100,@"2026-10-01"),Target,nil) && HaoGouSaveStatistics(history,historyPath,nil),@"read failure fixture initialized");
            FixtureWrite=NO;
            NSString *damaged=isHistory.boolValue?historyPath:Target;
            NSData *good=[NSData dataWithContentsOfFile:damaged];
            FixtureWrite=YES;
            if ([kind isEqual:@"malformed"]) Require([[@"invalid plist" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:damaged options:NSDataWritingAtomic error:nil],@"malformed fixture written");
            if ([kind isEqual:@"non_dictionary"]) Require([[NSPropertyListSerialization dataWithPropertyList:@[@"invalid root"] format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:damaged options:NSDataWritingAtomic error:nil],@"non-dictionary fixture written");
            if ([kind isEqual:@"invalid_fields"]) Require(HaoGouSaveStatistics(isHistory.boolValue?@{@"schema":@99,@"installedAt":installed,@"daily":history[@"daily"]}:@{@"day":@"invalid",@"total":@100,@"today":@12},damaged,nil),@"unknown fields fixture written");
            FixtureWrite=NO;
            NSData *before=[NSData dataWithContentsOfFile:Target],*historyBefore=[NSData dataWithContentsOfFile:historyPath];
            if ([kind isEqual:@"unreadable"]) Require(chmod(damaged.fileSystemRepresentation,0000)==0,@"file made unreadable");
            __block NSUInteger successes=0,failures=0;
            HaoGouStatisticsWriter *writer=[[HaoGouStatisticsWriter alloc] initWithCompletion:^(BOOL saved){if(saved)successes++;else failures++;}];
            [writer enqueueSnapshot:Snapshot(101,@"2026-10-02") toPath:Target];Drain(writer);
            if ([kind isEqual:@"unreadable"]) Require(chmod(damaged.fileSystemRepresentation,0600)==0,@"file permission restored");
            Require(failures==1 && successes==0,@"existing unreadable or invalid statistics report failure");
            Require([[NSData dataWithContentsOfFile:Target] isEqual:before] && [[NSData dataWithContentsOfFile:historyPath] isEqual:historyBefore],@"read failure preserves both statistics files exactly");
            FixtureWrite=YES;
            Require([good writeToFile:damaged options:NSDataWritingAtomic error:nil],@"known-good fixture restored");
            FixtureWrite=NO;
            [writer enqueueSnapshot:Snapshot(102,@"2026-10-03") toPath:Target];Drain(writer);
            NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:historyPath];
            Require(successes==1 && [saved[@"installedAt"] isEqual:installed] && [saved[@"daily"][@"2026-10-01"] isEqual:@100] &&
                saved[@"daily"][@"2026-10-02"] && saved[@"daily"][@"2026-10-03"],@"read failure retry keeps original history and every pending day");
            cases++;
        }
    }
    report[@"existing_unreadable_or_invalid_files_preserved"]=@(cases);
    report[@"read_failure_recovery_preserves_history_and_pending_days"]=@YES;
}

int main(int argc,const char **argv) {
    @autoreleasepool {
        if (argc!=2) return 64;
        NSString *root=[NSString stringWithUTF8String:argv[1]];
        NSDictionary *session=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"session.json"]] options:0 error:nil];
        if (![session[@"ready"] boolValue] || ![session[@"namespace"] hasPrefix:@"HT"] || ![root.lastPathComponent isEqual:session[@"namespace"]]) return 65;
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        Method method=NULL;Class dataClass=Nil;
        @try {
            NSString *directory=[root stringByAppendingPathComponent:@"statistics-writer"];
            Require([[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil],@"isolated directory created");
            Target=[directory stringByAppendingPathComponent:@"statistics.plist"];
            Gate=[NSCondition new];
            NSData *example=[NSPropertyListSerialization dataWithPropertyList:Snapshot(10,@"2026-10-16") format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
            dataClass=object_getClass(example);
            method=class_getInstanceMethod(dataClass,@selector(writeToFile:options:error:));
            Require(method!=NULL,@"atomic data writer available");
            OriginalWrite=method_getImplementation(method);
            class_replaceMethod(dataClass,@selector(writeToFile:options:error:),(IMP)WriteWithDelay,method_getTypeEncoding(method));
            HaoGouStatisticsWriter *writer=[[HaoGouStatisticsWriter alloc] initWithCompletion:^(BOOL saved){
                [Gate lock];if (saved) Successes++;else Failures++;[Gate unlock];
            }];
            BlockNext=YES;
            [writer enqueueSnapshot:Snapshot(10,@"2026-10-16") toPath:Target];
            __block NSUInteger pulses=0;
            NSTimer *heartbeat=[NSTimer scheduledTimerWithTimeInterval:0.005 repeats:YES block:^(NSTimer *timer){pulses++;}];
            NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:2];
            while (!Started() && deadline.timeIntervalSinceNow>0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
            Require(Started(),@"slow storage fixture entered");
            for (NSInteger count=11;count<=210;count++) [writer enqueueSnapshot:Snapshot(count,@"2026-10-16") toPath:Target];
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
            [heartbeat invalidate];
            Require(pulses>=5,@"main event loop responds while storage is blocked");
            Require(![writer waitUntilIdleBeforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]],@"exit drain respects its deadline");
            [Gate lock];Released=YES;[Gate broadcast];[Gate unlock];
            Drain(writer);
            Require([[[NSDictionary dictionaryWithContentsOfFile:Target] objectForKey:@"total"] integerValue]==210,@"latest queued counts persisted");
            Require(Writes==2 && Successes==2 && Failures==0 && !WriteOnMain,@"pending snapshots coalesced into two background writes");
            report[@"slow_storage_keeps_main_loop_responsive"]=@YES;
            report[@"coalesced_requests"]=@201;report[@"coalesced_writes"]=@(Writes);
            report[@"exit_drain_bounded"]=@YES;
            [writer enqueueSnapshot:Snapshot(210,@"2026-10-16") toPath:Target];Drain(writer);
            Require(Writes==2 && Successes==2,@"unchanged counts emit no feedback notification");
            report[@"unchanged_counts_do_not_notify"]=@YES;
            NSData *previous=[NSData dataWithContentsOfFile:Target];
            NSString *backup=[Target stringByAppendingString:@".previous"];
            NSFileManager *files=NSFileManager.defaultManager;
            Require([files moveItemAtPath:Target toPath:backup error:nil] && [files createDirectoryAtPath:Target withIntermediateDirectories:NO attributes:nil error:nil],@"destination failure fixture installed");
            [writer enqueueSnapshot:Snapshot(211,@"2026-10-16") toPath:Target];Drain(writer);
            Require(Failures==1 && [[NSData dataWithContentsOfFile:backup] isEqual:previous],@"failed save preserves previous bytes");
            Require([files removeItemAtPath:Target error:nil] && [files moveItemAtPath:backup toPath:Target error:nil],@"destination restored");
            [writer enqueueSnapshot:Snapshot(211,@"2026-10-16") toPath:Target];Drain(writer);
            Require(Successes==3 && [[[NSDictionary dictionaryWithContentsOfFile:Target] objectForKey:@"total"] integerValue]==211,@"same failed counts retry successfully");
            report[@"failure_preserves_previous_and_retries"]=@YES;
            [writer enqueueSnapshot:Snapshot(211,@"2026-10-17") toPath:Target];Drain(writer);
            Require(Successes==4 && [[[NSDictionary dictionaryWithContentsOfFile:Target] objectForKey:@"day"] isEqual:@"2026-10-17"],@"day rollover persists even with unchanged counts");
            report[@"day_rollover_saved"]=@YES;
            HaoGouStatisticsWriter *restarted=[[HaoGouStatisticsWriter alloc] initWithCompletion:^(BOOL saved){
                [Gate lock];if (saved) Successes++;else Failures++;[Gate unlock];
            }];
            NSUInteger before=Writes;
            [restarted enqueueSnapshot:Snapshot(211,@"2026-10-17") toPath:Target];Drain(restarted);
            Require(Writes==before && Successes==4,@"existing snapshot deduplicated after writer restart");
            report[@"existing_snapshot_preserved_on_restart"]=@YES;
            NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:HaoGouStatisticsHistoryPath(Target)];
            Require([saved[@"daily"][@"2026-10-16"] integerValue]==12 && [saved[@"daily"][@"2026-10-17"] integerValue]==12,@"daily history survives rollover and restart");
            NSDate *installed=saved[@"installedAt"];
            Require([installed isKindOfClass:NSDate.class],@"installation metadata recorded");
            [restarted enqueueSnapshot:@{@"total":@220,@"today":@0,@"day":@"2026-10-18",@"updated":NSDate.date} toPath:Target];Drain(restarted);
            saved=[NSDictionary dictionaryWithContentsOfFile:HaoGouStatisticsHistoryPath(Target)];
            Require([saved[@"daily"][@"2026-10-18"] isEqual:@0] && !saved[@"daily"][@"2026-10-15"],@"observed zero is distinct from missing history");
            Require([saved[@"installedAt"] isEqual:installed],@"installation metadata unchanged after restart");
            int locked=open([[Target stringByAppendingString:@".lock"] fileSystemRepresentation],O_RDWR);
            Require(locked>=0 && flock(locked,LOCK_EX|LOCK_NB)==0,@"external writer lock fixture ready");
            [restarted enqueueSnapshot:Snapshot(221,@"2026-10-19") toPath:Target];Drain(restarted);
            Require([[[NSDictionary dictionaryWithContentsOfFile:Target] objectForKey:@"day"] isEqual:@"2026-10-18"],@"busy writer preserves disk state");
            close(locked);
            [restarted enqueueSnapshot:Snapshot(222,@"2026-10-20") toPath:Target];Drain(restarted);
            saved=[NSDictionary dictionaryWithContentsOfFile:HaoGouStatisticsHistoryPath(Target)];
            Require([saved[@"daily"][@"2026-10-19"] integerValue]==12 && [saved[@"daily"][@"2026-10-20"] integerValue]==12,@"failed previous day carried into later retry");
            report[@"daily_history_zero_unknown_and_retry"]=@YES;
            report[@"installation_date_preserved"]=@YES;
            report[@"nonblocking_writer_lock"]=@YES;
            NSString *migration=[directory stringByAppendingPathComponent:@"migration.plist"];
            Require(HaoGouSaveStatistics(Snapshot(1000,@"2026-10-01"),migration,nil),@"legacy snapshot fixture ready");
            HaoGouStatisticsWriter *migrated=[[HaoGouStatisticsWriter alloc] initWithCompletion:nil];
            [migrated enqueueSnapshot:Snapshot(1000,@"2026-10-02") toPath:migration];Drain(migrated);
            NSDictionary *converted=[NSDictionary dictionaryWithContentsOfFile:HaoGouStatisticsHistoryPath(migration)];
            Require([converted[@"schema"] integerValue]==2 && [[[NSDictionary dictionaryWithContentsOfFile:migration] objectForKey:@"total"] integerValue]==1000 && [converted[@"daily"] count]==2,@"migration retains old total and known daily count");
            report[@"legacy_snapshot_migrated"]=@YES;
            BlockNext=YES;Entered=NO;Released=NO;
            [restarted enqueueSnapshot:Snapshot(230,@"2026-10-21") toPath:Target];
            deadline=[NSDate dateWithTimeIntervalSinceNow:2];
            while(!Started() && deadline.timeIntervalSinceNow>0)[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
            Require(Started(),@"cross-day slow write entered");
            [restarted enqueueSnapshot:Snapshot(231,@"2026-10-22") toPath:Target];
            [restarted enqueueSnapshot:Snapshot(232,@"2026-10-23") toPath:Target];
            [Gate lock];Released=YES;[Gate broadcast];[Gate unlock];Drain(restarted);
            saved=[NSDictionary dictionaryWithContentsOfFile:HaoGouStatisticsHistoryPath(Target)];
            Require(saved[@"daily"][@"2026-10-21"] && saved[@"daily"][@"2026-10-22"] && saved[@"daily"][@"2026-10-23"],@"pending coalescing retains every observed day");
            report[@"coalesced_day_rollovers_preserved"]=@YES;
            NSUInteger invalidBefore=Writes;
            [restarted enqueueSnapshot:Snapshot(233,@"2026-02-30") toPath:Target];Drain(restarted);
            Require(Writes==invalidBefore && HaoGouStatisticsValidDay(@"2024-02-29") && !HaoGouStatisticsValidDay(@"2025-02-29"),@"invalid dates rejected");
            report[@"calendar_dates_validated"]=@YES;
            NSData *historyBefore=[NSData dataWithContentsOfFile:HaoGouStatisticsHistoryPath(Target)];
            FixtureWrite=YES;
            BOOL legacyWrite=HaoGouSaveStatistics(Snapshot(250,@"2026-10-24"),Target,nil);
            FixtureWrite=NO;
            Require(legacyWrite,@"older-version snapshot write simulated");
            Require([[NSData dataWithContentsOfFile:HaoGouStatisticsHistoryPath(Target)] isEqual:historyBefore],@"older writer leaves separate history intact");
            HaoGouStatisticsWriter *other=[[HaoGouStatisticsWriter alloc] initWithCompletion:nil];
            [other enqueueSnapshot:Snapshot(251,@"2026-10-25") toPath:Target];Drain(other);
            [restarted enqueueSnapshot:Snapshot(252,@"2026-10-26") toPath:Target];Drain(restarted);
            saved=[NSDictionary dictionaryWithContentsOfFile:HaoGouStatisticsHistoryPath(Target)];
            Require(saved[@"daily"][@"2026-10-24"] && saved[@"daily"][@"2026-10-25"] && saved[@"daily"][@"2026-10-26"],@"independent writers merge disk history instead of stale cache");
            report[@"rollback_and_independent_writer_history"]=@YES;
            locked=open([[Target stringByAppendingString:@".lock"] fileSystemRepresentation],O_RDWR);
            Require(locked>=0 && flock(locked,LOCK_EX|LOCK_NB)==0,@"same-snapshot contention fixture ready");
            [restarted enqueueSnapshot:Snapshot(253,@"2026-10-27") toPath:Target];Drain(restarted);close(locked);
            [other enqueueSnapshot:Snapshot(253,@"2026-10-27") toPath:Target];Drain(other);
            NSUInteger recovered=Successes;
            [restarted enqueueSnapshot:Snapshot(253,@"2026-10-27") toPath:Target];Drain(restarted);
            Require(Successes==recovered+1,@"existing durable snapshot clears a previous save error once");
            [restarted enqueueSnapshot:Snapshot(253,@"2026-10-27") toPath:Target];Drain(restarted);
            Require(Successes==recovered+1,@"recovery confirmation does not feed back repeatedly");
            report[@"concurrent_recovery_notification_converges"]=@YES;
            VerifyReadFailures(directory,report);
            Require(!WriteOnMain,@"all writer scenarios stay off the main thread");
            report[@"writes_on_main_thread"]=@(WriteOnMain);
            report[@"passed"]=@YES;
        } @catch(NSException *exception) {
            report[@"passed"]=@NO;report[@"failure"]=exception.reason ?: exception.name;
        } @finally {
            if (Gate) {[Gate lock];Released=YES;[Gate broadcast];[Gate unlock];}
            if (method && OriginalWrite) class_replaceMethod(dataClass,@selector(writeToFile:options:error:),OriginalWrite,method_getTypeEncoding(method));
        }
        report[@"personal_data_read"]=@NO;
        NSData *json=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        [json writeToFile:[root stringByAppendingPathComponent:@"statistics-writer.json"] atomically:YES];
        puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
        return [report[@"passed"] boolValue]?0:1;
    }
}
