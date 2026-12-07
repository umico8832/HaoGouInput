#import "input_core_adapter.h"
#import "data_access_lock.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <sys/param.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <copyfile.h>

static thread_local bool Importing;
static unsigned FailedCopies;
static int FailNativeRename(const char *source,const char *destination) {
    const char *target=getenv("HG_IMPORT_FAIL_COPY");
    if (Importing && target && destination && !strcmp(target,destination)) { errno=ENOSPC; return -1; }
    return rename(source,destination);
}
static int FailGuardCopy(int source,int target,copyfile_state_t state,copyfile_flags_t flags) {
    char path[MAXPATHLEN];
    if (Importing && getenv("HG_IMPORT_FAIL_COPY") && !fcntl(target,F_GETPATH,path) && strstr(path,"/.haogou-save.")) {
        FailedCopies++;
        errno=ENOSPC;
        return -1;
    }
    return fcopyfile(source,target,state,flags);
}
__attribute__((used,section("__DATA,__interpose"))) static const struct {
    const void *replacement,*original;
} CopyFaults[]={{(const void *)FailNativeRename,(const void *)rename},{(const void *)FailGuardCopy,(const void *)fcopyfile}};
static int FailDictionarySync(int fd) {
    const char *profile=getenv("HG_IMPORT_FAIL_SYNC");
    char path[MAXPATHLEN];
    if (profile && !fcntl(fd,F_GETPATH,path) && !strcmp(path,profile)) { errno=ENOSPC; return -1; }
    return fsync(fd);
}
__attribute__((used,section("__DATA,__interpose"))) static const struct {
    const void *replacement, *original;
} SyncFault={(const void *)FailDictionarySync,(const void *)fsync};
static NSUInteger Count(id server) {
    return ((NSUInteger(*)(id,SEL))objc_msgSend)(server, sel_registerName("getV3UsrDictNum"));
}
static bool NativeFile(id server,const char *selector,NSString *path) {
    return ((BOOL(*)(id,SEL,id))objc_msgSend)(server,sel_registerName(selector),path);
}
static void Check(BOOL success, NSString *reason) {
    if (!success) @throw [NSException exceptionWithName:@"DictionaryImportTest" reason:reason userInfo:nil];
}
static NSString *Variable(const char *name) {
    const char *value=getenv(name);
    return value ? [NSString stringWithUTF8String:value] : nil;
}
static void Report(NSDictionary *result) {
    [[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] writeToFile:Variable("HG_IMPORT_REPORT") atomically:YES];
}
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static NSConnection *LegacyFixture;
@interface HGOriginalInputFixture : NSObject
@end
@implementation HGOriginalInputFixture
- (int)hgDictionaryHostPID {
    [NSData.data writeToFile:Variable("HG_LEGACY_CONTACT") atomically:YES];
    return getpid();
}
@end

static IMP OriginalImport;
static BOOL ObserveImport(id server,SEL selector,NSString *path) {
    int gate=HaoGouOpenBackupOperationLock(getenv("HG_IMPORT_LOCK_ROOT"),1);
    int reason=errno;
    if (gate>=0) close(gate);
    Importing=true;
    BOOL result=NO;
    @try { result=((BOOL(*)(id,SEL,id))OriginalImport)(server,selector,path); }
    @finally { Importing=false; }
    NSDictionary *observation=@{@"main":@(NSThread.isMainThread),@"excluded":@(gate<0 && reason==EWOULDBLOCK),
                                @"failed_copies":@(FailedCopies)};
    if (getenv("HG_IMPORT_CHECK_ROLLBACK")) dispatch_async(dispatch_get_main_queue(),^{
        HaoGouInputCore *core=[HaoGouInputCore attachWithError:nil];
        NSString *pinyin=Variable("HG_IMPORT_PINYIN"), *word=Variable("HG_IMPORT_WORD");
        BOOL composed=[core resetWithError:nil] && [core appendInput:pinyin error:nil];
        NSUInteger rank=composed ? [[core candidatesWithError:nil] indexOfObject:word] : NSNotFound;
        NSDictionary *state=@{@"rank":@(rank),@"composed":@(composed),@"count":@(Count(server))};
        [[NSJSONSerialization dataWithJSONObject:state options:0 error:nil] writeToFile:Variable("HG_IMPORT_CHECK_ROLLBACK") atomically:YES];
    });
    [[NSJSONSerialization dataWithJSONObject:observation options:0 error:nil]
        writeToFile:Variable("HG_IMPORT_LOCK_REPORT") atomically:YES];
    return result;
}
static NSUInteger SeedLarge(HaoGouInputCore *core) {
    NSArray<NSString *> *syllables=@[@"ma",@"niu",@"hu",@"tu",@"long",@"she",@"yang",@"hou",
                                      @"ji",@"gou",@"zhu",@"yu",@"shan",@"hai",@"lin",@"he",
                                      @"chun",@"xia",@"qiu",@"dong",@"feng",@"xue",@"yun",@"xing",
                                      @"jin",@"mu",@"shui",@"huo"];
    NSUInteger learned=0;
    for (NSString *a in syllables) for (NSString *b in syllables) for (NSString *c in syllables) @autoreleasepool {
        NSString *keys=[NSString stringWithFormat:@"%@%@%@",a,b,c];
        if (![core resetWithError:nil] || ![core appendInput:keys error:nil]) continue;
        for (int part=0;part<3;part++) {
            NSArray *choices=[core candidatesWithError:nil];
            NSUInteger index=[choices indexOfObjectPassingTest:^BOOL(NSString *text,NSUInteger i,BOOL *stop){
                return text.length==1;
            }];
            if (index==NSNotFound) break;
            NSError *error=nil;
            NSString *commit=[core selectCandidateAtIndex:index error:&error];
            if (commit) {
                if (commit.length==3 && [core learnSelectionWithError:nil]) learned++;
                break;
            }
            if (error.code!=HaoGouCoreCommitNotReady) break;
        }
    }
    return learned;
}

__attribute__((constructor)) static void Start(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        @try {
            if (getenv("HG_IMPORT_LOCK_ROOT")) {
                Method method=class_getInstanceMethod(objc_getClass("NotifyServerSogouInput"),sel_registerName("importUserDictCN:"));
                OriginalImport=method_setImplementation(method,(IMP)ObserveImport);
            }
            if (getenv("HG_LEGACY_NAME")) {
                LegacyFixture=[[NSConnection alloc] init];
                LegacyFixture.rootObject=[HGOriginalInputFixture new];
                Check([LegacyFixture registerName:Variable("HG_LEGACY_NAME")],@"register isolated original name");
            }
            id server=[objc_getClass("NotifyServerSogouInput") new];
            HaoGouInputCore *core=[HaoGouInputCore attachWithError:nil];
            Check(core!=nil,@"attach");
            NSString *word=Variable("HG_IMPORT_WORD"), *pinyin=Variable("HG_IMPORT_PINYIN");
            NSString *mode=Variable("HG_IMPORT_MODE");
            if ([mode isEqual:@"fixture"]) {
                for (int i=0;i<30;i++) {
                    Check([core resetWithError:nil] && [core appendInput:pinyin error:nil],@"compose");
                    NSArray *candidates=[core candidatesWithError:nil];
                    NSUInteger index=word ? [candidates indexOfObject:word] : 1;
                    Check(index<candidates.count,@"candidate");
                    word=candidates[index];
                    Check([[core selectCandidateAtIndex:index error:nil] isEqual:word] && [core learnSelectionWithError:nil],@"learn");
                }
                Check(NativeFile(server,"backupUserDictCN:",Variable("HG_IMPORT_BIN")),@"export");
            }
            if ([mode isEqual:@"large"]) {
                NSUInteger generated=SeedLarge(core);
                Check(NativeFile(server,"backupUserDictCN:",Variable("HG_IMPORT_BIN")),@"large export");
                Report(@{@"count":@(Count(server)),@"generated":@(generated),@"ok":@YES});
                return;
            }
            if ([mode isEqual:@"check"]) {
                Check([core resetWithError:nil] && [core appendInput:pinyin error:nil],@"query");
                NSArray *candidates=[core candidatesWithError:nil];
                Report(@{@"count":@(Count(server)),@"rank":@([candidates indexOfObject:word])});
                return;
            }
            Report(@{@"count":@(Count(server)),@"word":word?:@"",@"ok":@YES});
        } @catch (NSException *e) { Report(@{@"ok":@NO,@"reason":e.reason?:e.name}); }
    });
}
