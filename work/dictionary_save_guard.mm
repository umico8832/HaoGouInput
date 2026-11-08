#import "dictionary_save_guard.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <copyfile.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {

struct Scope {
    bool active = false;
    int failure = 0;
    unsigned hits = 0;
};

thread_local Scope CurrentScope;
static void *NativeCopyCaller;

struct IO {
    int (*copyData)(int source, int destination);
    int (*syncFile)(int descriptor);
    int (*replaceFile)(int sourceDirectory, const char *source, int destinationDirectory, const char *destination);
};

__attribute__((constructor)) static void ResolveNativeCopyCaller(void) {
    void *entry = dlsym(RTLD_MAIN_ONLY, "_ZN10t_fileUtil8CopyFileERK8t_saPathS2_");
    uint32_t instruction = 0;
    if (entry) memcpy(&instruction, static_cast<char *>(entry) + 0xfc, sizeof(instruction));
    if ((instruction & 0xfc000000) == 0x94000000)
        NativeCopyCaller = static_cast<char *>(entry) + 0x100;
}

static bool DictionaryName(const char *destination, char name[NAME_MAX + 1]) {
    if (!destination) return false;
    char destinationCopy[PATH_MAX];
    if (strlcpy(destinationCopy, destination, sizeof(destinationCopy)) >= sizeof(destinationCopy)) return false;
    const char *base = basename(destinationCopy);
    size_t length = base ? strlen(base) : 0;
    if (!base || strncmp(base, "sgim_", 5) != 0 || length < 10 || strcmp(base + length - 4, ".bin") != 0 ||
        strlcpy(name, base, NAME_MAX + 1) > NAME_MAX) return false;
    return true;
}

enum class ProfileLocation { Invalid, Inside, Outside };

static ProfileLocation LocateDestination(const char *destination, const char *profile, char parentPath[PATH_MAX], char name[NAME_MAX + 1]) {
    if (!destination || !profile || !*destination || !*profile) { errno = EINVAL; return ProfileLocation::Invalid; }
    char destinationCopy[PATH_MAX], profilePath[PATH_MAX];
    if (strlcpy(destinationCopy, destination, sizeof(destinationCopy)) >= sizeof(destinationCopy) ||
        strlcpy(profilePath, profile, sizeof(profilePath)) >= sizeof(profilePath)) { errno = ENAMETOOLONG; return ProfileLocation::Invalid; }
    if (!DictionaryName(destination, name)) { errno = EINVAL; return ProfileLocation::Invalid; }

    char parentCopy[PATH_MAX];
    strlcpy(parentCopy, destination, sizeof(parentCopy));
    char *parent = dirname(parentCopy);
    char canonicalProfile[PATH_MAX];
    struct stat profileStatus {};
    if (!realpath(profilePath, canonicalProfile) || stat(canonicalProfile, &profileStatus) != 0)
        return ProfileLocation::Invalid;
    if (!S_ISDIR(profileStatus.st_mode)) { errno = ENOTDIR; return ProfileLocation::Invalid; }
    if (!parent || !realpath(parent, parentPath)) return ProfileLocation::Invalid;
    return strcmp(parentPath, canonicalProfile) == 0 ? ProfileLocation::Inside : ProfileLocation::Outside;
}

static bool NativeTemporaryFile(const char *source) {
    if (!source || !strstr(source, "/.sogouinput/tmp")) return false;
    struct stat status {};
    return lstat(source, &status) == 0 && S_ISREG(status.st_mode);
}

static int CopyDataDefault(int source, int destination) {
    // The locked native call uses COPYFILE_ALL, including ACLs and xattrs.
    return fcopyfile(source, destination, nullptr, COPYFILE_ALL);
}

static int SyncDefault(int descriptor) { return fsync(descriptor); }
static int RenameDefault(int sourceDirectory, const char *source, int destinationDirectory, const char *destination) {
    return renameat(sourceDirectory, source, destinationDirectory, destination);
}

static int AtomicReplace(const char *source, const char *destination, const char *profile,
                         const IO *testIO) {
    char parentPath[PATH_MAX], targetName[NAME_MAX + 1];
    ProfileLocation location = LocateDestination(destination, profile, parentPath, targetName);
    if (location == ProfileLocation::Invalid) return -1;
    if (location != ProfileLocation::Inside || !NativeTemporaryFile(source)) {
        errno = EINVAL;
        return -1;
    }

    int sourceFD = -1, temporaryFD = -1, directoryFD = -1;
    bool created = false;
    int result = -1;
    int targetResult = -1;
    struct stat sourceStatus {}, targetStatus {};
    char temporaryName[NAME_MAX + 1] = {};
    sourceFD = open(source, O_RDONLY | O_NOFOLLOW);
    if (sourceFD < 0) goto finish;
    if (fstat(sourceFD, &sourceStatus) != 0 || !S_ISREG(sourceStatus.st_mode) || sourceStatus.st_uid != geteuid()) {
        errno = EINVAL;
        goto finish;
    }
    directoryFD = open(parentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (directoryFD < 0) goto finish;
    targetResult = fstatat(directoryFD, targetName, &targetStatus, AT_SYMLINK_NOFOLLOW);
    if (targetResult == 0 && !S_ISREG(targetStatus.st_mode)) {
        errno = EINVAL;
        goto finish;
    }
    if (targetResult != 0 && errno != ENOENT) goto finish;

    for (unsigned attempt = 0; attempt < 16; ++attempt) {
        snprintf(temporaryName, sizeof(temporaryName), ".haogou-save.%08x", arc4random());
        temporaryFD = openat(directoryFD, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, sourceStatus.st_mode & 0777);
        if (temporaryFD >= 0) break;
        if (errno != EEXIST) goto finish;
    }
    if (temporaryFD < 0) { errno = EEXIST; goto finish; }
    created = true;

    {
        int (*copyData)(int, int) = testIO && testIO->copyData ? testIO->copyData : CopyDataDefault;
        int (*syncFile)(int) = testIO && testIO->syncFile ? testIO->syncFile : SyncDefault;
        int (*replaceFile)(int, const char *, int, const char *) = testIO && testIO->replaceFile ? testIO->replaceFile : RenameDefault;
        if (copyData(sourceFD, temporaryFD) != 0) goto finish;
        if (fchmod(temporaryFD, sourceStatus.st_mode & 0777) != 0) goto finish;
        if (syncFile(temporaryFD) != 0) goto finish;
        if (close(temporaryFD) != 0) { temporaryFD = -1; goto finish; }
        temporaryFD = -1;
        targetResult = fstatat(directoryFD, targetName, &targetStatus, AT_SYMLINK_NOFOLLOW);
        if (targetResult == 0 && !S_ISREG(targetStatus.st_mode)) {
            errno = EINVAL;
            goto finish;
        }
        if (targetResult != 0 && errno != ENOENT) goto finish;
        if (replaceFile(directoryFD, temporaryName, directoryFD, targetName) != 0) goto finish;
        created = false;
        result = 0;
    }

finish:
    {
        int saved = errno;
        if (sourceFD >= 0) close(sourceFD);
        if (temporaryFD >= 0) close(temporaryFD);
        if (created && directoryFD >= 0) unlinkat(directoryFD, temporaryName, 0);
        if (directoryFD >= 0) close(directoryFD);
        errno = saved;
    }
    return result;
}

static NSString *CurrentProfile(void) {
    Class config = objc_getClass("SGInputConfig");
    SEL shared = sel_registerName("sharedInstance"), preference = sel_registerName("preferencefilePath");
    Method sharedMethod = config ? class_getClassMethod(config, shared) : nullptr;
    Method preferenceMethod = config ? class_getInstanceMethod(config, preference) : nullptr;
    if (!sharedMethod || !preferenceMethod || strcmp(method_getTypeEncoding(sharedMethod), "@16@0:8") != 0 ||
        strcmp(method_getTypeEncoding(preferenceMethod), "@16@0:8") != 0) return nil;
    id instance = ((id (*)(id, SEL))objc_msgSend)((id)config, shared);
    id path = instance ? ((id (*)(id, SEL))objc_msgSend)(instance, preference) : nil;
    return [path isKindOfClass:NSString.class] ? [path stringByDeletingLastPathComponent] : nil;
}

__attribute__((noinline)) static int GuardedCopyFile(const char *source, const char *destination, copyfile_state_t state, copyfile_flags_t flags) {
    void *caller = __builtin_return_address(0);
    // dyld exempts the interposing image's own binding, so this calls through
    // without resolving a symbol again from inside the replacement.
    if (!NativeCopyCaller || caller != NativeCopyCaller) return copyfile(source, destination, state, flags);
    char targetName[NAME_MAX + 1];
    if (!DictionaryName(destination, targetName) || !NativeTemporaryFile(source)) return copyfile(source, destination, state, flags);
    @autoreleasepool {
    NSString *profile = CurrentProfile();
    if (!profile.length) {
        if (CurrentScope.active && CurrentScope.failure == 0) CurrentScope.failure = EIO;
        errno = EIO;
        return -1;
    }
    char parentPath[PATH_MAX];
    ProfileLocation location = LocateDestination(destination, profile.fileSystemRepresentation, parentPath, targetName);
    if (location == ProfileLocation::Outside) return copyfile(source, destination, state, flags);
    if (location == ProfileLocation::Invalid) {
        if (CurrentScope.active && CurrentScope.failure == 0) CurrentScope.failure = errno ?: EIO;
        return -1;
    }
    if (CurrentScope.active) CurrentScope.hits++;
    int result = AtomicReplace(source, destination, profile.fileSystemRepresentation, nullptr);
    if (result == 0) {
        return 0;
    }
    if (CurrentScope.active && CurrentScope.failure == 0) CurrentScope.failure = errno ?: EIO;
    return -1;
    }
}

__attribute__((used)) static struct { const void *replacement; const void *original; } CopyFileInterpose
__attribute__((section("__DATA,__interpose"))) = { (const void *)GuardedCopyFile, (const void *)copyfile };

}  // namespace

extern "C" void HaoGouSaveGuardBegin(void) {
    CurrentScope.active = true;
    CurrentScope.failure = 0;
    CurrentScope.hits = 0;
}

extern "C" int HaoGouSaveGuardTakeFailure(void) {
    int failure = CurrentScope.failure;
    CurrentScope.active = false;
    CurrentScope.failure = 0;
    return failure;
}

#ifdef HAOGOU_SAVE_GUARD_TEST
extern "C" int HaoGouSaveGuardTestAtomicReplace(const char *source, const char *destination,
                                                   const char *profile, const HaoGouSaveGuardTestIO *io) {
    const IO testIO = io ? IO{io->copyData, io->syncFile, io->replaceFile} : IO{};
    return AtomicReplace(source, destination, profile, io ? &testIO : nullptr);
}

extern "C" unsigned HaoGouSaveGuardTestTakeHitCount(void) {
    unsigned hits = CurrentScope.hits;
    CurrentScope.hits = 0;
    return hits;
}

extern "C" int HaoGouSaveGuardTestPassThroughCopy(const char *source, const char *destination) {
    return GuardedCopyFile(source, destination, nullptr, COPYFILE_DATA);
}
#endif
