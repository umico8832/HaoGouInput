#import "statistics_storage.h"
#include <sys/file.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <cmath>
#include <errno.h>

static NSDateFormatter *DayFormatter(void) {
    NSDateFormatter *formatter=[NSDateFormatter new];
    formatter.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    formatter.dateFormat=@"yyyy-MM-dd";formatter.lenient=NO;
    return formatter;
}
NSString *HaoGouStatisticsDayKey(NSDate *date) { return [DayFormatter() stringFromDate:date]; }
NSString *HaoGouStatisticsHistoryPath(NSString *path) {return [path.stringByDeletingPathExtension stringByAppendingString:@".history.plist"];}
BOOL HaoGouStatisticsValidDay(NSString *day) {
    if (![day isKindOfClass:NSString.class] || day.length!=10) return NO;
    const char *s=day.UTF8String;if(!s || strlen(s)!=10 || s[4]!='-' || s[7]!='-')return NO;
    for(int i=0;i<10;i++)if(i!=4 && i!=7 && (s[i]<'0' || s[i]>'9'))return NO;
    int year=(s[0]-'0')*1000+(s[1]-'0')*100+(s[2]-'0')*10+s[3]-'0';
    int month=(s[5]-'0')*10+s[6]-'0',date=(s[8]-'0')*10+s[9]-'0';
    if(year<1 || month<1 || month>12 || date<1)return NO;
    const int days[]={31,28,31,30,31,30,31,31,30,31,30,31};
    return date<=days[month-1]+(month==2 && year%4==0 && (year%100!=0 || year%400==0));
}
static BOOL ValidCount(id value) {
    if (![value isKindOfClass:NSNumber.class]) return NO;
    double count=[value doubleValue];
    return std::isfinite(count) && count>=0 && count<=(double)LLONG_MAX && std::floor(count)==count;
}
static BOOL ReadStatistics(NSString *path,NSDictionary **snapshot) {
    *snapshot=nil;
    struct stat info={};
    if (lstat(path.fileSystemRepresentation,&info)!=0) return errno==ENOENT;
    if (!S_ISREG(info.st_mode)) return NO;
    NSData *data=[NSData dataWithContentsOfFile:path options:0 error:nil];
    id value=data?[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil]:nil;
    if (![value isKindOfClass:NSDictionary.class]) return NO;
    *snapshot=value;
    return YES;
}
static BOOL ValidHistory(NSDictionary *history) {
    if (!history) return YES;
    NSDictionary *daily=history[@"daily"];
    if (![history[@"schema"] isEqual:@2] || ![history[@"installedAt"] isKindOfClass:NSDate.class] ||
        ![daily isKindOfClass:NSDictionary.class] || daily.count>36600) return NO;
    for (id day in daily) if (!HaoGouStatisticsValidDay(day) || !ValidCount(daily[day])) return NO;
    return YES;
}
static void AddRecords(NSMutableDictionary *records,NSDictionary *snapshot) {
    if ([snapshot[@"daily"] isKindOfClass:NSDictionary.class] && [snapshot[@"daily"] count]<=36600) {
        [snapshot[@"daily"] enumerateKeysAndObjectsUsingBlock:^(id day,id count,BOOL *stop){
            if (HaoGouStatisticsValidDay(day) && ValidCount(count) && (!records[day] || [count compare:records[day]]==NSOrderedDescending)) records[day]=count;
        }];
    }
    NSString *day=snapshot[@"day"];NSNumber *count=snapshot[@"today"];
    if (HaoGouStatisticsValidDay(day) && ValidCount(count) && (!records[day] || [count compare:records[day]]==NSOrderedDescending)) records[day]=count;
}
static NSDictionary *MergeRecords(NSDictionary *previous,NSDictionary *snapshot) {
    NSMutableDictionary *records=[NSMutableDictionary dictionary];
    AddRecords(records,previous);AddRecords(records,snapshot);
    NSMutableDictionary *merged=[snapshot mutableCopy];merged[@"daily"]=records;
    return merged;
}
static NSDictionary *StoredSnapshot(NSDictionary *previous,NSDictionary *snapshot,NSString *path) {
    NSMutableDictionary *merged=[MergeRecords(previous,snapshot) mutableCopy];
    merged[@"schema"]=@2;
    NSDate *installed=previous[@"installedAt"];
    if (![installed isKindOfClass:NSDate.class]) {
        NSString *directory=path.stringByDeletingLastPathComponent;
        if ([directory.stringByDeletingLastPathComponent.lastPathComponent isEqual:@"InputMethod"])
            directory=directory.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        installed=[[NSFileManager.defaultManager attributesOfItemAtPath:directory.stringByResolvingSymlinksInPath error:nil] objectForKey:NSFileCreationDate];
        if (![installed isKindOfClass:NSDate.class] || installed.timeIntervalSinceNow>0) installed=NSDate.date;
    }
    merged[@"installedAt"]=installed;
    return merged;
}

BOOL HaoGouSaveStatistics(NSDictionary *snapshot, NSString *path, NSError **error) {
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:snapshot
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    return data && [data writeToFile:path options:NSDataWritingAtomic error:error];
}

static BOOL SameCounts(NSDictionary *first, NSDictionary *second) {
    return first && second && [first[@"total"] isEqual:second[@"total"]] &&
        [first[@"today"] isEqual:second[@"today"]] && [first[@"day"] isEqual:second[@"day"]] &&
        [first[@"schema"] isEqual:second[@"schema"]] && [first[@"daily"] isEqual:second[@"daily"]] &&
        [first[@"installedAt"] isEqual:second[@"installedAt"]];
}

@implementation HaoGouStatisticsWriter {
    NSCondition *_condition;
    dispatch_queue_t _queue;
    NSDictionary *_pendingSnapshot;
    NSString *_pendingPath;
    NSDictionary *_savedSnapshot;
    NSString *_savedPath;
    NSDictionary *_failedSnapshot;
    NSString *_failedPath;
    void (^_completion)(BOOL);
    BOOL _active;
    BOOL _hadFailure;
}
- (instancetype)initWithCompletion:(void (^)(BOOL))completion {
    self=[super init];
    if (self) {
        _condition=[NSCondition new];
        _queue=dispatch_queue_create("dev.haogou.statistics-storage",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
        _completion=[completion copy];
    }
    return self;
}
- (void)enqueueSnapshot:(NSDictionary *)snapshot toPath:(NSString *)path {
    if (!path.length || !HaoGouStatisticsValidDay(snapshot[@"day"]) || !ValidCount(snapshot[@"total"]) || !ValidCount(snapshot[@"today"])) return;
    [_condition lock];
    _pendingSnapshot=[_pendingPath isEqual:path]?MergeRecords(_pendingSnapshot,snapshot):[snapshot copy];
    _pendingPath=[path copy];
    if (!_active) {
        _active=YES;
        dispatch_async(_queue,^{ [self drain]; });
    }
    [_condition unlock];
}
- (void)drain {
    for (;;) {
        @autoreleasepool {
            [_condition lock];
            NSDictionary *snapshot=_pendingSnapshot;
            NSString *path=_pendingPath;
            _pendingSnapshot=nil;
            _pendingPath=nil;
            if (!snapshot) {
                _active=NO;
                [_condition broadcast];
                [_condition unlock];
                return;
            }
            [_condition unlock];
            if([_failedPath isEqual:path])snapshot=MergeRecords(_failedSnapshot,snapshot);
            int lock=open([[path stringByAppendingString:@".lock"] fileSystemRepresentation],O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0600);
            struct stat info={};
            if (lock<0 || fstat(lock,&info)!=0 || !S_ISREG(info.st_mode) || info.st_uid!=getuid() || info.st_nlink!=1 || flock(lock,LOCK_EX|LOCK_NB)!=0) {
                if(lock>=0)close(lock);
                _failedSnapshot=snapshot;_failedPath=path;
                _hadFailure=YES;
                if(_completion)_completion(NO);
                continue;
            }
            _savedPath=path;
            NSString *historyPath=HaoGouStatisticsHistoryPath(path);
            NSDictionary *latest=nil,*history=nil;
            if (!ReadStatistics(path,&latest) || !ReadStatistics(historyPath,&history) || !ValidHistory(history) ||
                (latest && (!HaoGouStatisticsValidDay(latest[@"day"]) || !ValidCount(latest[@"total"]) || !ValidCount(latest[@"today"])))) {
                _failedSnapshot=snapshot;_failedPath=path;_hadFailure=YES;
                close(lock);
                if (_completion) _completion(NO);
                continue;
            }
            NSMutableDictionary *previous=[history mutableCopy] ?: [NSMutableDictionary dictionary];
            if(latest)[previous addEntriesFromDictionary:latest];
            _savedSnapshot=previous;
            NSDictionary *stored=StoredSnapshot(_savedSnapshot,snapshot,path);
            // Unchanged counts must not emit success: the settings observer requests another refresh.
            if (SameCounts(_savedSnapshot,stored)) {
                _failedSnapshot=nil;_failedPath=nil;close(lock);
                if(_hadFailure){_hadFailure=NO;if(_completion)_completion(YES);}
                continue;
            }
            NSError *error=nil;
            NSDictionary *daily=@{@"schema":@2,@"installedAt":stored[@"installedAt"],@"daily":stored[@"daily"]};
            BOOL saved=[history isEqual:daily] || HaoGouSaveStatistics(daily,historyPath,&error);
            NSDictionary *counts=@{@"total":stored[@"total"],@"today":stored[@"today"],@"day":stored[@"day"],@"updated":stored[@"updated"] ?: NSDate.date};
            if(saved && (!latest || ![latest[@"total"] isEqual:counts[@"total"]] || ![latest[@"today"] isEqual:counts[@"today"]] || ![latest[@"day"] isEqual:counts[@"day"]]))
                saved=HaoGouSaveStatistics(counts,path,&error);
            if (saved) {_savedSnapshot=stored;_failedSnapshot=nil;_failedPath=nil;}
            else {_failedSnapshot=snapshot;_failedPath=path;}
            _hadFailure=!saved;
            close(lock);
            if (_completion) _completion(saved);
        }
    }
}
- (BOOL)waitUntilIdleBeforeDate:(NSDate *)deadline {
    [_condition lock];
    while (_active) {
        if (![_condition waitUntilDate:deadline]) break;
    }
    BOOL idle=!_active;
    [_condition unlock];
    return idle;
}
@end
