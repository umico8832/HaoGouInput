// 验证：SwiftUI 动态库能否在被注入的设置进程内加载并渲染。只在隔离 HT 会话运行，后台渲染，不显示窗口。
#import <AppKit/AppKit.h>
#import <dlfcn.h>
__attribute__((constructor)) static void Spike(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        void *handle=dlopen(getenv("HAOGOU_UI_DYLIB"),RTLD_NOW);
        report[@"dlopen"]=@(handle!=NULL);
        if (!handle) report[@"error"]=[NSString stringWithUTF8String:dlerror()];
        else {
            typedef void *(*Entry)(void);
            Entry entry=(Entry)dlsym(handle,"HaoGouSettingsUIShow");
            report[@"entry"]=@(entry!=NULL);
            if (entry) {
                NSWindow *window=(__bridge_transfer NSWindow *)entry();
                NSView *content=window.contentView;
                [content layoutSubtreeIfNeeded];
                report[@"content_class"]=NSStringFromClass(content.class);
                NSBitmapImageRep *rep=[content bitmapImageRepForCachingDisplayInRect:content.bounds];
                [content cacheDisplayInRect:content.bounds toBitmapImageRep:rep];
                NSData *png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                [png writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_UI_SHOT")] atomically:YES];
                report[@"png_bytes"]=@(png.length);
                report[@"window_visible"]=@(window.isVisible);
                report[@"passed"]=@(png.length>2000 && !window.isVisible);
            }
        }
        [[NSJSONSerialization dataWithJSONObject:report options:0 error:nil] writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_UI_REPORT")] atomically:YES];
    });
}
