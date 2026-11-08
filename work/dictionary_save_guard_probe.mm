#import "dictionary_save_guard.h"
#import <Foundation/Foundation.h>
#include <copyfile.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#ifndef HAOGOU_SAVE_GUARD_TEST
#error "Build this probe with HAOGOU_SAVE_GUARD_TEST."
#endif

#ifdef HAOGOU_SAVE_GUARD_NATIVE_STUB
static NSString *SyntheticProfile;

@interface SGInputConfig : NSObject
+ (id)sharedInstance;
- (NSString *)preferencefilePath;
@end

@implementation SGInputConfig
+ (id)sharedInstance {
    static id instance;
    if (!instance) instance = [SGInputConfig new];
    return instance;
}
- (NSString *)preferencefilePath { return [SyntheticProfile stringByAppendingPathComponent:@"preferences.ini"]; }
@end

// Match only the native call offset; the synthetic stub contains no engine code.
asm(".text\n.globl __ZN10t_fileUtil8CopyFileERK8t_saPathS2_\n.p2align 2\n"
    "__ZN10t_fileUtil8CopyFileERK8t_saPathS2_:\n"
    "sub sp, sp, #16\nstp x29, x30, [sp]\nmov x29, sp\n"
    ".rept 60\nnop\n.endr\nbl _copyfile\n"
    "ldp x29, x30, [sp]\nadd sp, sp, #16\nret\n");
extern "C" int SyntheticNativeCopy(const char *, const char *, copyfile_state_t, copyfile_flags_t)
    asm("__ZN10t_fileUtil8CopyFileERK8t_saPathS2_");
#endif

namespace {

static int CopyDefault(int source, int destination) { return fcopyfile(source, destination, nullptr, COPYFILE_ALL); }
static int SyncDefault(int descriptor) { return fsync(descriptor); }
static int RenameDefault(int sourceDirectory, const char *source, int destinationDirectory, const char *destination) {
    return renameat(sourceDirectory, source, destinationDirectory, destination);
}
static int FailCopy(int, int) { errno = EIO; return -1; }
static int FailPartialCopy(int, int destination) {
    if (write(destination, "partial", 7) != 7) return -1;
    errno = ENOSPC;
    return -1;
}
static int FailSync(int) { errno = EIO; return -1; }
static int FailRename(int, const char *, int, const char *) { errno = EIO; return -1; }

static void Require(bool condition, NSString *message) {
    if (!condition) @throw [NSException exceptionWithName:@"DictionarySaveGuardProbe" reason:message userInfo:nil];
}

static void Write(NSString *path, NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    Require([data writeToFile:path options:NSDataWritingAtomic error:nil], @"cannot write synthetic fixture");
}

static NSString *Read(NSString *path) {
    return [[NSString alloc] initWithData:[NSData dataWithContentsOfFile:path] encoding:NSUTF8StringEncoding];
}

static int Replace(NSString *source, NSString *target, NSString *profile, const HaoGouSaveGuardTestIO *io) {
    return HaoGouSaveGuardTestAtomicReplace(source.fileSystemRepresentation, target.fileSystemRepresentation,
                                             profile.fileSystemRepresentation, io);
}

static void RequireNoGuardTemporary(NSString *profile) {
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:profile error:nil])
        Require(![name hasPrefix:@".haogou-save."], @"guard temporary file leaked");
}

}  // namespace

int main(void) {
    @autoreleasepool {
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"haogou-save-guard-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        @try {
        NSString *profile = [root stringByAppendingPathComponent:@"profile"];
        NSString *nativeTemp = [root stringByAppendingPathComponent:@"native-home/.sogouinput"];
        NSString *source = [nativeTemp stringByAppendingPathComponent:@"tmp-source"];
        NSString *target = [profile stringByAppendingPathComponent:@"sgim_gd_usr.bin"];
        NSError *error = nil;
        Require([[NSFileManager defaultManager] createDirectoryAtPath:nativeTemp withIntermediateDirectories:YES attributes:nil error:&error], error.localizedDescription);
        Require([[NSFileManager defaultManager] createDirectoryAtPath:profile withIntermediateDirectories:YES attributes:nil error:&error], error.localizedDescription);
        Write(target, @"old");
        Write(source, @"new");
        HaoGouSaveGuardTestIO normal = {CopyDefault, SyncDefault, RenameDefault};
        Require(Replace(source, target, profile, &normal) == 0 && [Read(target) isEqual:@"new"], @"successful replacement failed");
        const char *attribute = "dev.haogou.synthetic-save-metadata";
        Require(setxattr(source.fileSystemRepresentation, attribute, "metadata", 8, 0, 0) == 0, @"cannot set synthetic extended attribute");
        Require(Replace(source, target, profile, nullptr) == 0, @"default replacement failed");
        char metadata[8] = {};
        Require(getxattr(target.fileSystemRepresentation, attribute, metadata, sizeof(metadata), 0, 0) == 8 &&
                memcmp(metadata, "metadata", 8) == 0, @"replacement lost native COPYFILE_ALL metadata");
        RequireNoGuardTemporary(profile);

        HaoGouSaveGuardTestIO failures[] = {
            {FailCopy, SyncDefault, RenameDefault},
            {FailPartialCopy, SyncDefault, RenameDefault},
            {CopyDefault, FailSync, RenameDefault},
            {CopyDefault, SyncDefault, FailRename},
        };
        for (const auto &failure : failures) {
            Write(target, @"old"); Write(source, @"new");
            Require(Replace(source, target, profile, &failure) != 0 && [Read(target) isEqual:@"old"], @"failure replaced existing synthetic dictionary");
            RequireNoGuardTemporary(profile);
        }
        [[NSFileManager defaultManager] removeItemAtPath:target error:nil];
        HaoGouSaveGuardTestIO partialFailure = {FailPartialCopy, SyncDefault, RenameDefault};
        Require(Replace(source, target, profile, &partialFailure) == -1 && errno == ENOSPC,
                @"partial-copy failure did not preserve its error");
        Require(![[NSFileManager defaultManager] fileExistsAtPath:target], @"partial-copy failure created a dictionary");
        RequireNoGuardTemporary(profile);

        Write(source, @"new");
        [[NSFileManager defaultManager] removeItemAtPath:target error:nil];
        Require(symlink(source.fileSystemRepresentation, target.fileSystemRepresentation) == 0, @"cannot create synthetic symlink");
        Require(Replace(source, target, profile, &normal) != 0 && [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:target error:nil] != nil,
                @"symbolic-link target was replaced");
        RequireNoGuardTemporary(profile);
        NSString *nonNativeSource = [root stringByAppendingPathComponent:@"plain-source"];
        Write(nonNativeSource, @"new");
        [[NSFileManager defaultManager] removeItemAtPath:target error:nil]; Write(target, @"old");
        Require(Replace(nonNativeSource, target, profile, &normal) != 0 && [Read(target) isEqual:@"old"], @"non-native source was accepted");
        NSString *passThroughTarget = [root stringByAppendingPathComponent:@"not-a-dictionary.bin"];
        Require(HaoGouSaveGuardTestPassThroughCopy(nonNativeSource.fileSystemRepresentation, passThroughTarget.fileSystemRepresentation) == 0 &&
                [Read(passThroughTarget) isEqual:@"new"], @"non-protected copy did not pass through");
#ifdef HAOGOU_SAVE_GUARD_NATIVE_STUB
        SyntheticProfile = profile;
        Write(source, @"native");
        HaoGouSaveGuardBegin();
        Require(SyntheticNativeCopy(source.fileSystemRepresentation, target.fileSystemRepresentation, nullptr, COPYFILE_ALL) == 0 &&
                [Read(target) isEqual:@"native"] && HaoGouSaveGuardTakeFailure() == 0 && HaoGouSaveGuardTestTakeHitCount() == 1,
                @"native copy did not reach the guard");
        NSString *outside = [root stringByAppendingPathComponent:@"sgim_outside.bin"];
        HaoGouSaveGuardBegin();
        Require(SyntheticNativeCopy(source.fileSystemRepresentation, outside.fileSystemRepresentation, nullptr, COPYFILE_ALL) == 0 &&
                [Read(outside) isEqual:@"native"] && HaoGouSaveGuardTakeFailure() == 0 && HaoGouSaveGuardTestTakeHitCount() == 0,
                @"native copy outside the current profile did not pass through");
        Write(target, @"old");
        for (NSString *invalidProfile in @[[root stringByAppendingPathComponent:@"missing-profile"], nonNativeSource]) {
            SyntheticProfile = invalidProfile;
            HaoGouSaveGuardBegin();
            Require(SyntheticNativeCopy(source.fileSystemRepresentation, target.fileSystemRepresentation, nullptr, COPYFILE_ALL) == -1 &&
                    HaoGouSaveGuardTakeFailure() != 0 && [Read(target) isEqual:@"old"],
                    @"unresolved profile fell back to an unprotected copy");
        }
        SyntheticProfile = nil;
        HaoGouSaveGuardBegin();
        Require(SyntheticNativeCopy(source.fileSystemRepresentation, target.fileSystemRepresentation, nullptr, COPYFILE_ALL) == -1 &&
                HaoGouSaveGuardTakeFailure() == EIO && [Read(target) isEqual:@"old"],
                @"unavailable profile fell back to an unprotected copy");
        SyntheticProfile = profile;
        NSString *unresolvedTarget = [profile stringByAppendingPathComponent:@"missing-parent/sgim_gd_usr.bin"];
        HaoGouSaveGuardBegin();
        Require(SyntheticNativeCopy(source.fileSystemRepresentation, unresolvedTarget.fileSystemRepresentation, nullptr, COPYFILE_ALL) == -1 &&
                HaoGouSaveGuardTakeFailure() != 0 && [Read(target) isEqual:@"old"],
                @"unresolved target parent fell back to an unprotected copy");
        [[NSFileManager defaultManager] removeItemAtPath:target error:nil];
        Require(symlink(source.fileSystemRepresentation, target.fileSystemRepresentation) == 0, @"cannot create native-dispatch symlink fixture");
        HaoGouSaveGuardBegin();
        Require(SyntheticNativeCopy(source.fileSystemRepresentation, target.fileSystemRepresentation, nullptr, COPYFILE_ALL) == -1 &&
                HaoGouSaveGuardTakeFailure() != 0 && [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:target error:nil] != nil,
                @"native dispatch replaced a symbolic-link target");
        RequireNoGuardTemporary(profile);
        SyntheticProfile = nil;
#endif
        puts("{\"passed\":true}");
        } @finally {
            [[NSFileManager defaultManager] removeItemAtPath:root error:nil];
        }
    }
    return 0;
}
