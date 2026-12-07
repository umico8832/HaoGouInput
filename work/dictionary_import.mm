#import "dictionary_import.h"
#import "dictionary_save_guard.h"
#import "data_access_lock.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <atomic>
#include <utility>
#include <initializer_list>
#include <copyfile.h>
#include <dlfcn.h>
#include <libproc.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *DataRoot;
static NSString *const OriginalName = @"SOGOU_NOTIFY_SERVER";

static NSString *ServiceName(NSString *name) {
    return [name isEqual:OriginalName] ? [HAOGOU_INPUT_SOURCE stringByAppendingString:@".preferencesDO"] : name;
}

@protocol HGDictionaryService
- (int)hgDictionaryHostPID;
- (bycopy NSDictionary *)hgAppendChineseDictionary:(bycopy NSString *)request;
@end

NSErrorDomain const HaoGouDictionaryImportErrorDomain=@"HaoGouDictionaryImport";
static NSDictionary *Failure(HaoGouDictionaryImportError code,NSString *reason) {
    return @{@"code":@(code),@"error":reason};
}
static NSString *RequestDirectory(NSString *request) {
    return [DataRoot stringByAppendingPathComponent:[@".dictionary-import-" stringByAppendingString:request]];
}

#ifdef SG_OFF_PREFERENCES
static IMP OriginalLookup;
static id Lookup(id cls, SEL selector, NSString *name, NSString *host) {
    return ((id(*)(id,SEL,id,id))OriginalLookup)(cls,selector,ServiceName(name),host);
}

static NSDictionary *StageSelection(NSURL *file,NSString *path) {
    int source=open(file.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NONBLOCK);
    if (source<0) return Failure(HaoGouDictionaryInvalidFile,@"无法读取所选词库文件。");
    struct stat st;
    NSDictionary *failure=nil;
    if (fstat(source,&st) || !S_ISREG(st.st_mode) || st.st_size<40 || st.st_size>UINT32_MAX) {
        failure=Failure(HaoGouDictionaryInvalidFile,@"词库文件为空、不完整或大小无效。");
    } else {
        int output=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC,0600);
        if (output<0) failure=Failure(HaoGouDictionaryStorageFailure,@"无法创建词库临时文件。");
        else {
            BOOL copied=fcopyfile(source,output,nullptr,COPYFILE_DATA)==0;
            if (close(output) || !copied) failure=Failure(HaoGouDictionaryStorageFailure,@"无法暂存所选词库文件。");
        }
    }
    close(source);
    return failure;
}

static NSDictionary *SendImport(NSURL *file) {
    if (!file.isFileURL || [file.pathExtension caseInsensitiveCompare:@"bin"]!=NSOrderedSame)
        return Failure(HaoGouDictionaryInvalidFile,@"请选择本地中文用户词库 .bin 文件。");
    NSPort *port=[NSConnection connectionWithRegisteredName:ServiceName(OriginalName) host:nil].sendPort;
    if (!port) return Failure(HaoGouDictionaryServiceUnavailable,@"未连接到好狗输入法，请先切换到好狗输入法。");
    // 独立接收端口避免更改旧设置代理缓存的协议及回复超时。
    NSConnection *connection=[[NSConnection alloc] initWithReceivePort:[NSMachPort port] sendPort:port];
    if (!connection) return Failure(HaoGouDictionaryServiceUnavailable,@"未连接到好狗输入法，请先切换到好狗输入法。");
    NSString *request=NSUUID.UUID.UUIDString;
    NSString *dir=RequestDirectory(request);
    BOOL created=NO, scoped=NO, sent=NO;
    @try {
        connection.requestTimeout=5;
        connection.replyTimeout=5;
        NSDistantObject *proxy=connection.rootProxy;
        [proxy setProtocolForProxy:@protocol(HGDictionaryService)];
        id<HGDictionaryService> service=(id)proxy;
        int pid=[service hgDictionaryHostPID];
        char actual[PROC_PIDPATHINFO_MAXSIZE]={};
        NSString *outer=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        NSString *expected=[NSBundle bundleWithPath:outer].executablePath.stringByResolvingSymlinksInPath;
        if (pid<=1 || proc_pidpath(pid,actual,sizeof(actual))<=0 ||
            ![expected isEqualToString:[NSFileManager.defaultManager stringWithFileSystemRepresentation:actual length:strlen(actual)]])
            return Failure(HaoGouDictionaryServiceUnavailable,@"词库服务与当前输入法不匹配。");
        if (mkdir(dir.fileSystemRepresentation,0700)) return Failure(HaoGouDictionaryStorageFailure,@"无法创建导入临时目录。");
        created=YES;
        scoped=[file startAccessingSecurityScopedResource];
        NSDictionary *stagingError=StageSelection(file,[dir stringByAppendingPathComponent:@"selected.bin"]);
        if (stagingError) return stagingError;
        connection.replyTimeout=600;
        sent=YES;
        NSDictionary *reply=[service hgAppendChineseDictionary:request];
        if ([reply[@"success"] isEqual:@YES] || [reply[@"error"] isKindOfClass:NSString.class]) return reply;
        return Failure(HaoGouDictionaryResultUnknown,@"输入法未返回有效的导入结果。");
    } @catch (NSException *exception) {
        return Failure(sent ? HaoGouDictionaryResultUnknown : HaoGouDictionaryServiceUnavailable,
                       sent ? @"与输入法的连接中断，无法确认本次导入结果。" : @"无法连接到当前输入法的词库服务。");
    } @finally {
        [connection invalidate];
        if (scoped) [file stopAccessingSecurityScopedResource];
        if (created) [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
    }
}

void HaoGouImportChineseDictionary(NSURL *file, void (^completion)(NSNumber *, NSError *)) {
    static std::atomic_bool busy(false);
    BOOL started=!busy.exchange(true);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSDictionary *reply=nil;
        @try { reply=started ? SendImport(file) : Failure(HaoGouDictionaryBusy,@"正在导入另一份词库。"); }
        @catch (NSException *exception) { reply=Failure(HaoGouDictionaryResultUnknown,@"无法完成词库导入。"); }
        NSString *reason=reply[@"error"];
        NSNumber *count=reply[@"added"];
        NSError *error=reason ? [NSError errorWithDomain:HaoGouDictionaryImportErrorDomain code:[reply[@"code"] integerValue]
            userInfo:@{NSLocalizedDescriptionKey:reason}] : nil;
        dispatch_async(dispatch_get_main_queue(),^{
            if (started) busy=false;
            completion(count,error);
        });
    });
}
#else
static IMP OriginalRegister;
static BOOL Register(id conn, SEL selector, NSString *name) {
    return ((BOOL(*)(id,SEL,id))OriginalRegister)(conn,selector,ServiceName(name));
}
static int HostPID(id self, SEL cmd) { return getpid(); }

static bool NativeFile(id server,const char *method,NSString *path) {
    return ((BOOL(*)(id,SEL,id))objc_msgSend)(server,sel_registerName(method),path);
}
static NSInteger ChineseEntryCount(id server) {
    return ((NSInteger(*)(id,SEL))objc_msgSend)(server,sel_registerName("getV3UsrDictNum"));
}

static BOOL HasChineseHeader(NSString *path) {
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if (fd<0) return NO;
    struct stat st;
    uint8_t head[40];
    BOOL valid=!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_nlink==1 && read(fd,head,sizeof(head))==sizeof(head)
        && memcmp(head,"SGPU",4)==0;
    // GD 导出的 32 位总长度含文件头；原生读取器本身会接收部分短读。
    uint32_t total=0;
    if (valid) memcpy(&total,head+16,sizeof(total));
    valid=valid && total==st.st_size;
    close(fd);
    return valid;
}

static BOOL SyncFile(NSString *path) {
    int fd=open(path.fileSystemRepresentation,O_RDWR|O_NOFOLLOW|O_CLOEXEC);
    if (fd<0) return NO;
    BOOL synced=fsync(fd)==0;
    return close(fd)==0 && synced;
}

static NSDictionary *Append(id server, NSString *input, NSString *transaction, BOOL *retainCheckpoint) {
    if (!HasChineseHeader(input)) return Failure(HaoGouDictionaryInvalidFile,@"文件不完整或不是搜狗 Mac 中文用户词库。");
    NSString *profile;
#ifdef HAOGOU_TEST_SANDBOX
    profile=[DataRoot stringByAppendingPathComponent:@"InputMethod/" HAOGOU_TEST_NAMESPACE "PY"];
#else
    profile=[DataRoot stringByAppendingPathComponent:@"InputMethod/HaoGouPY"];
#endif
    NSString *live=[profile stringByAppendingPathComponent:@"sgim_gd_usr.bin"];
    NSString *checkpoint=[transaction stringByAppendingPathComponent:@"before.bin"];
    struct stat state;
    BOOL hadFile=lstat(live.fileSystemRepresentation,&state)==0;
    if ((hadFile && (!S_ISREG(state.st_mode) || state.st_nlink!=1)) || (!hadFile && errno!=ENOENT))
        return Failure(HaoGouDictionaryStorageFailure,@"现有词库文件无法安全访问。");
    NSString *nativeBackup=[profile stringByAppendingPathComponent:@"usrdict_backup.bin"];
    if (lstat(nativeBackup.fileSystemRepresentation,&state)==0 || errno!=ENOENT)
        return Failure(HaoGouDictionaryBusy,@"原生词库还原点已被占用。");
    // 锁定核心的 GD 词典编号为 3。只调用 ReloadDict 会重新挂上合并后的缓存。
    auto manager=(void*(*)())dlsym(RTLD_MAIN_ONLY,"_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager11GetInstanceEv");
    auto getItem=(void*(*)(void*,int))dlsym(RTLD_MAIN_ONLY,"_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager11GetDictItemE12e_dictTypeID");
    auto reload=(bool(*)(void*,void*))dlsym(RTLD_MAIN_ONLY,"_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager10ReloadDictEPN26sgime_kernelbase_namespace10t_dictItemE");
    auto clearCache=(void(*)(void*,int))dlsym(RTLD_MAIN_ONLY,"_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager14ClearAsyncDictE12e_dictTypeID");
    auto unload=(bool(*)(void*,int))dlsym(RTLD_MAIN_ONLY,"_ZN19_sgime_core_pinyin_9n_newDict13t_dictManager16ManualUnloadDictE12e_dictTypeID");
    if (!manager || !getItem || !reload || !clearCache || !unload) return Failure(HaoGouDictionaryServiceUnavailable,@"输入引擎不支持此词库操作。");
    void *engine=manager(), *item=engine ? getItem(engine,3) : nullptr;
    if (!item) return Failure(HaoGouDictionaryServiceUnavailable,@"中文输入引擎尚未就绪。");
    auto readDisk=[&] {
        clearCache(engine,3);
        unload(engine,3);
        return reload(engine,item);
    };
    NSInteger before=ChineseEntryCount(server);
    if (before<0) return Failure(HaoGouDictionaryNativeFailure,@"无法读取现有中文词库状态。");
    HaoGouSaveGuardBegin();
    BOOL saved=NativeFile(server,"backupUserDictCN:",checkpoint);
    int saveError=HaoGouSaveGuardTakeFailure();
    BOOL exists=[NSFileManager.defaultManager fileExistsAtPath:live];
    if (!saved || saveError || (exists && (!HasChineseHeader(checkpoint) || !SyncFile(checkpoint) ||
        ![NSFileManager.defaultManager contentsEqualAtPath:live andPath:checkpoint])) || (!exists && before))
        return Failure(HaoGouDictionaryStorageFailure,@"无法保存现有词库，导入已中止。");
    HaoGouSaveGuardBegin();
    BOOL merged=NO;
    @try { merged=NativeFile(server,"importUserDictCN:",input); }
    @catch (NSException *exception) { merged=NO; }
    int mergeError=HaoGouSaveGuardTakeFailure();
    if (merged && !mergeError && HasChineseHeader(live)) {
        BOOL synced=SyncFile(live);
        NSInteger after=ChineseEntryCount(server);
        if (synced && after>=before && readDisk() && ChineseEntryCount(server)==after) {
            // 原生计数含同词的多条索引记录，导入器只返回布尔值。
            return @{@"success":@YES};
        }
    }
    // 同卷硬链接让原子还原无需再次分配词库大小的空间。保留原副本直到重读成功。
    NSString *restore=[transaction stringByAppendingPathComponent:@"restore.bin"];
    BOOL unchanged=exists && [NSFileManager.defaultManager contentsEqualAtPath:live andPath:checkpoint];
    BOOL restored=exists ? (unchanged || (link(checkpoint.fileSystemRepresentation,restore.fileSystemRepresentation)==0 &&
                            rename(restore.fileSystemRepresentation,live.fileSystemRepresentation)==0))
                         : (unlink(live.fileSystemRepresentation)==0 || errno==ENOENT);
    if (!restored || !readDisk() || ChineseEntryCount(server)!=before) {
        *retainCheckpoint=YES;
        return Failure(HaoGouDictionaryRollbackFailure,@"导入失败，无法确认原词库已恢复。");
    }
    if (!hadFile && before==0 && exists && unlink(live.fileSystemRepresentation)!=0 && errno!=ENOENT)
        return Failure(HaoGouDictionaryRollbackFailure,@"导入失败，无法还原首次写入前的状态。");
    return Failure(mergeError || merged ? HaoGouDictionaryStorageFailure : HaoGouDictionaryNativeFailure,
                   mergeError || merged ? @"词库写入失败。" : @"词库不完整或引擎无法写入词库。");
}

static NSDictionary *Receive(id server, SEL cmd, NSString *request) {
    if (!NSThread.isMainThread || ![request isKindOfClass:NSString.class] || ![[[NSUUID alloc] initWithUUIDString:request].UUIDString isEqual:request])
        return Failure(HaoGouDictionaryInvalidFile,@"无效的导入请求。");
    int gate=HaoGouOpenBackupOperationLock(DataRoot.fileSystemRepresentation,1);
    if (gate<0) return Failure(errno==EWOULDBLOCK ? HaoGouDictionaryBusy : HaoGouDictionaryStorageFailure,
                               errno==EWOULDBLOCK ? @"备份、恢复或导入正在进行，无法取得数据操作锁。" : @"无法打开数据操作锁。");
    NSString *dir=RequestDirectory(request);
    @try {
        // 回滚副本由输入进程独立持有，设置进程断开或超时不能提前清除。
        NSString *transaction=[DataRoot stringByAppendingPathComponent:[@".dictionary-rollback-" stringByAppendingString:request]];
        if (mkdir(transaction.fileSystemRepresentation,0700)) return Failure(HaoGouDictionaryStorageFailure,@"无法创建词库还原点。");
        NSString *source=[dir stringByAppendingPathComponent:@"selected.bin"];
        NSString *input=[transaction stringByAppendingPathComponent:@"selected.bin"];
        BOOL retainCheckpoint=NO;
        NSDictionary *reply=rename(source.fileSystemRepresentation,input.fileSystemRepresentation)==0
            ? Append(server,input,transaction,&retainCheckpoint) : Failure(HaoGouDictionaryStorageFailure,@"暂存词库已不可读取。");
        if (!retainCheckpoint)
            [NSFileManager.defaultManager removeItemAtPath:transaction error:nil];
        return reply;
    } @finally { close(gate); }
}
#endif

void HaoGouInstallDictionaryImport(NSString *dataRoot) {
    DataRoot=[dataRoot copy];
#ifdef SG_OFF_PREFERENCES
    Method method=class_getClassMethod(NSConnection.class,@selector(rootProxyForConnectionWithRegisteredName:host:));
    if (!method) _exit(78);
    OriginalLookup=method_setImplementation(method,(IMP)Lookup);
#else
    Class server=objc_getClass("NotifyServerSogouInput");
    Protocol *protocol=@protocol(HGDictionaryService);
    for (const auto &entry : {std::pair<SEL,IMP>{@selector(hgDictionaryHostPID),(IMP)HostPID},
                             {@selector(hgAppendChineseDictionary:),(IMP)Receive}}) {
        auto description=protocol_getMethodDescription(protocol,entry.first,YES,YES);
        if (!description.types || !class_addMethod(server,entry.first,entry.second,description.types)) _exit(78);
    }
    Method method=class_getInstanceMethod(NSConnection.class,@selector(registerName:));
    if (!method) _exit(78);
    OriginalRegister=method_setImplementation(method,(IMP)Register);
#endif
}
