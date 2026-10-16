#import "statistics_storage.h"

BOOL HaoGouSaveStatistics(NSDictionary *snapshot, NSString *path, NSError **error) {
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:snapshot
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    return data && [data writeToFile:path options:NSDataWritingAtomic error:error];
}

static BOOL SameCounts(NSDictionary *first, NSDictionary *second) {
    return first && second && [first[@"total"] isEqual:second[@"total"]] &&
        [first[@"today"] isEqual:second[@"today"]] && [first[@"day"] isEqual:second[@"day"]];
}

@implementation HaoGouStatisticsWriter {
    NSCondition *_condition;
    dispatch_queue_t _queue;
    NSDictionary *_pendingSnapshot;
    NSString *_pendingPath;
    NSDictionary *_savedSnapshot;
    NSString *_savedPath;
    void (^_completion)(BOOL);
    BOOL _active;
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
    if (!snapshot || !path.length) return;
    [_condition lock];
    _pendingSnapshot=[snapshot copy];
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
            if (![_savedPath isEqualToString:path]) {
                _savedPath=path;
                _savedSnapshot=[NSDictionary dictionaryWithContentsOfFile:path];
            }
            // Unchanged counts must not emit success: the settings observer requests another refresh.
            if (SameCounts(_savedSnapshot,snapshot)) continue;
            NSError *error=nil;
            BOOL saved=HaoGouSaveStatistics(snapshot,path,&error);
            if (saved) _savedSnapshot=snapshot;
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
