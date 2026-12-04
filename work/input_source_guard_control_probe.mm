#import <AppKit/AppKit.h>
#import <objc/message.h>

// 由隔离设置进程加载；等原生沙盒建立后才调用与产品同源的 Swift 客户端。
extern "C" void RunGuardControlTest(BOOL sandboxed);
__attribute__((constructor)) static void StartGuardControlTest(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        id status = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"HaoGouTestIsolation"), @selector(status));
        RunGuardControlTest([status[@"sandbox_ready"] boolValue]);
    });
}
