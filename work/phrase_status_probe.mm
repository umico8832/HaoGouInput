#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

static void Report(NSDictionary *report) {
    [[NSJSONSerialization dataWithJSONObject:report options:0 error:nil] writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_PHRASE_STATUS_REPORT")] atomically:YES];
}
__attribute__((constructor)) static void VerifyPhraseStatus(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSString *source=[NSString stringWithUTF8String:getenv("HAOGOU_STATUS_SOURCE")];
        NSString *request=NSUUID.UUID.UUIDString;
        __block NSDictionary *reply=nil;
        id observer=[[NSDistributedNotificationCenter defaultCenter] addObserverForName:[source stringByAppendingString:@".customPhraseStatus"] object:NSBundle.mainBundle.bundleIdentifier queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            if ([note.userInfo[@"request"] isEqual:request]) reply=note.userInfo;
        }];
        [[NSDistributedNotificationCenter defaultCenter] postNotificationName:[source stringByAppendingString:@".requestCustomPhraseStatus"] object:nil userInfo:@{@"request":request,@"target":@"dev.ht000t.preferences"} deliverImmediately:YES];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,200*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            BOOL wrongTargetIgnored=reply==nil;
            [[NSDistributedNotificationCenter defaultCenter] postNotificationName:[source stringByAppendingString:@".requestCustomPhraseStatus"] object:nil userInfo:@{@"request":request,@"target":NSBundle.mainBundle.bundleIdentifier} deliverImmediately:YES];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                NSSet *keys=[NSSet setWithArray:@[@"request",@"version",@"engine_ready",@"engine_init_calls",@"resources_available",@"engine_codes",@"save_attempted",@"save_stage",@"system_error"]];
                BOOL shape=reply && [[NSSet setWithArray:reply.allKeys] isEqual:keys] && [reply[@"engine_codes"] count]==3;
                BOOL ready=[reply[@"engine_ready"] boolValue] && [reply[@"resources_available"] boolValue] && [reply[@"engine_init_calls"] integerValue]>0;
                Report(@{@"passed":@(wrongTargetIgnored && shape && ready && ![reply[@"save_attempted"] boolValue]),@"wrong_target_ignored":@(wrongTargetIgnored),@"status_fields_only":@(shape),@"engine_ready":@(ready),@"personal_data_read":@NO});
                [[NSDistributedNotificationCenter defaultCenter] removeObserver:observer];
            });
        });
    });
}
