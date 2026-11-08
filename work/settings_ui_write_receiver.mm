#import <AppKit/AppKit.h>

__attribute__((constructor)) static void ObserveWrites(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSDictionary *env=NSProcessInfo.processInfo.environment;
        NSMutableArray *notifications=[NSMutableArray array];
        NSDistributedNotificationCenter *center=NSDistributedNotificationCenter.defaultCenter;
        NSArray *names=[NSJSONSerialization JSONObjectWithData:[env[@"HAOGOU_WRITE_NOTIFICATIONS"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        for (NSString *name in names) [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            [notifications addObject:@{@"name":note.name,@"object":note.object ?: NSNull.null,@"userInfo":note.userInfo ?: NSNull.null}];
        }];
        [center addObserverForName:env[@"HAOGOU_WRITE_BARRIER"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                NSDictionary *ack=@{@"token":note.object,@"notifications":[notifications copy]};
                [[NSJSONSerialization dataWithJSONObject:ack options:0 error:nil] writeToFile:env[@"HAOGOU_WRITE_ACK"] atomically:YES];
                [notifications removeAllObjects];
            });
        }];
        [@"ready" writeToFile:env[@"HAOGOU_WRITE_READY"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}
