// 设置控件清单探针：只在隔离 HT 会话中运行，列出三张原生设置页的控件、action 与持有它们的 ivar。
// 不修改任何设置值，不读取个人数据。用于新设置界面的控件映射表。
#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static id Object(id receiver,const char *name) { return [receiver respondsToSelector:sel_registerName(name)]?((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(name)):nil; }

static void CollectOwners(id owner,NSString *ownerName,NSMapTable *names,NSMutableSet *visited,int depth) {
    if (!owner || depth>2 || [visited containsObject:[NSValue valueWithNonretainedObject:owner]]) return;
    [visited addObject:[NSValue valueWithNonretainedObject:owner]];
    for (Class cls=object_getClass(owner);cls && cls!=NSObject.class && cls!=NSViewController.class && cls!=NSResponder.class && cls!=NSWindowController.class;cls=class_getSuperclass(cls)) {
        unsigned count=0;Ivar *ivars=class_copyIvarList(cls,&count);
        for (unsigned i=0;i<count;i++) {
            const char *type=ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0]!='@') continue;
            id value=object_getIvar(owner,ivars[i]);
            if (!value) continue;
            NSString *name=[NSString stringWithFormat:@"%@.%s",ownerName,ivar_getName(ivars[i])];
            if ([value isKindOfClass:NSView.class] && ![names objectForKey:value]) [names setObject:name forKey:value];
            if (([NSStringFromClass([value class]) hasPrefix:@"SG"] && ![value isKindOfClass:NSView.class] && ![value isKindOfClass:NSWindow.class]) || [value isKindOfClass:NSViewController.class])
                CollectOwners(value,NSStringFromClass([value class]),names,visited,depth+1);
        }
        free(ivars);
    }
}
static NSDictionary *Describe(NSView *view,NSMapTable *names,NSView *root) {
    NSMutableDictionary *d=[NSMutableDictionary dictionary];
    d[@"class"]=NSStringFromClass(view.class);
    d[@"hidden"]=@(view.hidden);
    NSRect f=[view convertRect:view.bounds toView:root];
    d[@"frame"]=@[@((int)f.origin.x),@((int)f.origin.y),@((int)f.size.width),@((int)f.size.height)];
    if ([names objectForKey:view]) d[@"ivar"]=[names objectForKey:view];
    if (view.identifier) d[@"identifier"]=view.identifier;
    if ([view isKindOfClass:NSControl.class]) {
        NSControl *c=(NSControl *)view;
        d[@"enabled"]=@(c.enabled);
        if (c.action) d[@"action"]=NSStringFromSelector(c.action);
        if (c.target) d[@"target"]=NSStringFromClass([c.target class]);
        d[@"tag"]=@(c.tag);
    }
    if ([view isKindOfClass:NSPopUpButton.class]) {
        NSPopUpButton *p=(NSPopUpButton *)view;
        d[@"items"]=p.itemTitles;d[@"selected"]=@(p.indexOfSelectedItem);
        NSMutableArray *actions=[NSMutableArray array];
        for (NSMenuItem *item in p.itemArray) [actions addObject:item.action?NSStringFromSelector(item.action):@""];
        d[@"item_actions"]=actions;
    } else if ([view isKindOfClass:NSButton.class]) {
        NSButton *b=(NSButton *)view;
        d[@"title"]=b.title ?: @"";d[@"state"]=@(b.state);
        d[@"bezel"]=@(b.bezelStyle);
        @try { d[@"button_type"]=[[b.cell valueForKey:@"_buttonType"] description] ?: @""; } @catch (NSException *e) {}
    } else if ([view isKindOfClass:NSSlider.class]) {
        NSSlider *s=(NSSlider *)view;d[@"value"]=@(s.doubleValue);d[@"min"]=@(s.minValue);d[@"max"]=@(s.maxValue);
    } else if ([view isKindOfClass:NSTextField.class]) {
        NSTextField *t=(NSTextField *)view;d[@"text"]=t.stringValue ?: @"";d[@"editable"]=@(t.editable);
    } else if ([view isKindOfClass:NSSegmentedControl.class]) {
        NSSegmentedControl *s=(NSSegmentedControl *)view;NSMutableArray *labels=[NSMutableArray array];
        for (NSInteger i=0;i<s.segmentCount;i++) [labels addObject:[s labelForSegment:i] ?: @""];
        d[@"segments"]=labels;d[@"selected"]=@(s.selectedSegment);
    }
    if (![view isKindOfClass:NSControl.class] && view.subviews.count) {
        NSMutableArray *children=[NSMutableArray array];
        for (NSView *child in view.subviews) [children addObject:Describe(child,names,root)];
        d[@"children"]=children;
    }
    return d;
}
__attribute__((constructor)) static void Inventory(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try {
            id controller=Object((id)objc_getClass("SGOfflinePreferencesRuntime"),"currentController");
            report[@"controller"]=NSStringFromClass([controller class]);
            NSMutableArray *pages=[NSMutableArray array];
            for (NSInteger index=1;index<=3;index++) {
                ((void(*)(id,SEL,NSInteger))objc_msgSend)(controller,sel_registerName("toolbarWillSwitchToIndex:"),index);
                NSView *root=index==2?Object(controller,"m_viewkeyPress"):index==3?Object(controller,"m_viewadvance"):Object(Object(controller,"commonViewViewController"),"view");
                NSMapTable *names=[NSMapTable strongToStrongObjectsMapTable];
                CollectOwners(controller,NSStringFromClass([controller class]),names,[NSMutableSet set],0);
                NSMutableArray *views=[NSMutableArray array];
                for (NSView *child in root.subviews) [views addObject:Describe(child,names,root)];
                [pages addObject:@{@"index":@(index),@"root":NSStringFromClass(root.class),@"views":views}];
            }
            report[@"pages"]=pages;
            NSMutableArray *ivarNames=[NSMutableArray array];
            unsigned count=0;Ivar *ivars=class_copyIvarList(object_getClass(controller),&count);
            for (unsigned i=0;i<count;i++) [ivarNames addObject:[NSString stringWithFormat:@"%s %s",ivar_getName(ivars[i]),ivar_getTypeEncoding(ivars[i])?:""]];
            free(ivars);
            report[@"controller_ivars"]=ivarNames;
            report[@"passed"]=@YES;
        } @catch (NSException *e) {report[@"passed"]=@NO;report[@"error"]=e.reason ?: e.name;}
        NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];
        [data writeToFile:[NSString stringWithUTF8String:getenv("HAOGOU_INVENTORY_REPORT")] atomically:YES];
    });
}
