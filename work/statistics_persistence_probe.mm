#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "input_core_adapter.h"

static NSInteger Total=123,Today=12;
static NSUInteger SyncSaves,Notifications,Polls;
static IMP OriginalSave;
static NSArray *Candidates;
static HaoGouInputCore *Core;
static NSString *Path,*ReportPath,*SourceID;
static BOOL SecondSnapshot;

static NSInteger FixtureTotal(id object,SEL selector) {return Total;}
static NSInteger FixtureToday(id object,SEL selector,long day) {return Today;}
static void CountSyncSave(id object,SEL selector) {
    SyncSaves++;
    ((void(*)(id,SEL))OriginalSave)(object,selector);
}
static void Request(void) {
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:[SourceID stringByAppendingString:@".requestLocalStatistics"] object:nil userInfo:nil deliverImmediately:YES];
}
static void Finish(NSString *failure) {
    NSDictionary *result=@{@"passed":@(!failure),@"failure":failure ?: @"",
        @"sync_dictionary_saves_from_statistics":@(SyncSaves),@"save_notifications":@(Notifications),
        @"native_composition_preserved":@([[Core candidatesWithError:nil] isEqual:Candidates]),
        @"personal_data_read":@NO,@"system_keyboard_events":@NO};
    [[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil] writeToFile:ReportPath atomically:YES];
}
static void Check(void) {
    NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:Path];
    if ([saved[@"total"] integerValue]==123 && !SecondSnapshot) {
        SecondSnapshot=YES;Total=124;Request();
    } else if ([saved[@"total"] integerValue]==124 && SecondSnapshot) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            NSString *failure=SyncSaves?@"statistics forced a synchronous dictionary save":nil;
            if (!failure && (Notifications<2 || Notifications>3)) failure=@"save notifications did not converge";
            if (!failure && ![[Core candidatesWithError:nil] isEqual:Candidates]) failure=@"statistics changed the active composition";
            Finish(failure);
        });
        return;
    }
    if (++Polls>100) {Finish(@"statistics snapshot did not arrive");return;}
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{Check();});
}
__attribute__((constructor)) static void BeginStatisticsProbe(void) {
    NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
    if (!identifier.length || [identifier rangeOfString:@"^dev\\.ht[0-9]{3}t\\.inputmethod$" options:NSRegularExpressionSearch].location==NSNotFound) _exit(65);
    SourceID=[identifier stringByAppendingString:@".pinyin"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        ReportPath=[NSString stringWithUTF8String:getenv("HAOGOU_STATISTICS_REPORT")];
        NSError *error=nil;
        Core=[HaoGouInputCore attachWithError:&error];
        if (!Core || ![Core resetWithError:&error] || ![Core appendInput:@"nihao" error:&error]) {Finish(@"native input runtime unavailable");return;}
        Candidates=[Core candidatesWithError:&error];
        if (!Candidates.count) {Finish(@"native candidates unavailable");return;}
        id config=((id(*)(id,SEL))objc_msgSend)((id)objc_getClass("SGInputConfig"),sel_registerName("sharedInstance"));
        NSString *preferences=((id(*)(id,SEL))objc_msgSend)(config,sel_registerName("preferencefilePath"));
        Path=[preferences.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"LocalInputStatistics.plist"];
        Method total=class_getClassMethod(objc_getClass("SGEngineStats"),sel_registerName("totalInput"));
        Method today=class_getClassMethod(objc_getClass("SGEngineStats"),sel_registerName("wordCountByDay:"));
        Method save=class_getClassMethod(objc_getClass("SGDictPersistence"),sel_registerName("saveUsrDict"));
        if (!total || !today || !save) {Finish(@"native statistics ABI unavailable");return;}
        method_setImplementation(total,(IMP)FixtureTotal);method_setImplementation(today,(IMP)FixtureToday);
        OriginalSave=method_setImplementation(save,(IMP)CountSyncSave);
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:[SourceID stringByAppendingString:@".statisticsSaveStatus"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *notification){
            Notifications++;
            Request();
        }];
        for (NSUInteger request=0;request<100;request++) Request();
        Check();
    });
}
