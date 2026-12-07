#import "dictionary_import.h"
#import <AppKit/AppKit.h>
#import "data_access_lock.h"
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *Env(const char *name) { return [NSString stringWithUTF8String:getenv(name)]; }

__attribute__((constructor)) static void Start(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSString *path=Env("HG_IMPORT_BIN");
        int lock=-1;
        if (getenv("HG_BACKUP_GATE")) lock=HaoGouOpenBackupOperationLock(getenv("HG_BACKUP_GATE"),1);
        BOOL ownsLock=!getenv("HG_BACKUP_GATE") || lock>=0;
        BOOL mapped=NO;
        if (getenv("HG_IMPORT_EXPECT_SOURCE")) {
            NSDistantObject *proxy=[NSConnection rootProxyForConnectionWithRegisteredName:@"SOGOU_NOTIFY_SERVER" host:nil];
            NSString *service=[Env("HG_IMPORT_EXPECT_SOURCE") stringByAppendingString:@".preferencesDO"];
            NSPort *target=[NSMachBootstrapServer.sharedInstance portForName:service];
            mapped=target && [proxy.connectionForProxy.sendPort isEqual:target];
        }
        BOOL occupied=[NSMachBootstrapServer.sharedInstance portForName:@"SOGOU_NOTIFY_SERVER"]!=nil;
        BOOL fixture=getenv("HG_LEGACY_NAME") && [NSMachBootstrapServer.sharedInstance portForName:Env("HG_LEGACY_NAME")]!=nil;
        NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;
        HaoGouImportChineseDictionary([NSURL fileURLWithPath:path],^(NSNumber *count,NSError *error){
            if (lock>=0) close(lock);
            BOOL background=NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier!=getpid();
            for (NSWindow *w in NSApp.windows) background=background && !w.visible;
            NSDictionary *result=@{@"error":error.localizedDescription?:@"",@"code":@(error.code),@"count":count?:NSNull.null,
                @"originalOccupied":@(occupied),@"fixtureOccupied":@(fixture),@"mapped":@(mapped),@"lock":@(ownsLock),@"main":@(NSThread.isMainThread),@"background":@(background),
                @"seconds":@(NSProcessInfo.processInfo.systemUptime-start)};
            [[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] writeToFile:Env("HG_IMPORT_REPORT") atomically:YES];
        });
    });
}
