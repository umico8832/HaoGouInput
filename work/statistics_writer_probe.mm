#import "statistics_storage.h"
#import <objc/runtime.h>

static IMP OriginalWrite;
static NSCondition *Gate;
static NSString *Target;
static BOOL BlockNext,Entered,Released,WriteOnMain;
static NSUInteger Writes,Successes,Failures;

static void Require(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:@"StatisticsWriterFailure" reason:reason userInfo:nil];
}
static BOOL WriteWithDelay(id data,SEL selector,NSString *path,NSUInteger options,NSError **error) {
    if ([path isEqualToString:Target]) {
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
