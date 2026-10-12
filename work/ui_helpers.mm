#import "ui_helpers.h"
#import <objc/runtime.h>

static const char ScrollViewKey=0;

NSRect HaoGouConstrainedFrame(NSRect frame, NSRect available) {
    NSRect bounds=NSInsetRect(available,8,8);
    frame.size.height=MIN(frame.size.height,bounds.size.height);
    frame.origin.x=MAX(NSMinX(bounds),MIN(frame.origin.x,NSMaxX(bounds)-frame.size.width));
    frame.origin.y=MAX(NSMinY(bounds),MIN(frame.origin.y,NSMaxY(bounds)-frame.size.height));
    return frame;
}

void HaoGouFitNumber(NSTextField *field, NSString *text) {
    CGFloat size=40;
    NSFont *font=nil;
    do {
        font=[NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightMedium];
        if ([text sizeWithAttributes:@{NSFontAttributeName:font}].width<=field.bounds.size.width-4 || size<=10) break;
        size-=1;
    } while (YES);
    field.font=font;
    field.stringValue=text;
    field.lineBreakMode=NSLineBreakByClipping;
    field.usesSingleLineMode=YES;
}

void HaoGouUnwrapPanel(NSWindow *panel) {
    NSScrollView *scroll=objc_getAssociatedObject(panel,&ScrollViewKey);
    if (scroll && panel.contentView==scroll) {
        NSView *document=scroll.documentView;
        [panel setContentSize:document.frame.size];
        scroll.documentView=nil;
        panel.contentView=document;
        document.autoresizingMask=NSViewNotSizable;
    }
    objc_setAssociatedObject(panel,&ScrollViewKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void HaoGouFitPanel(NSWindow *panel, NSSize naturalContentSize, NSRect available) {
    if (!panel || NSIsEmptyRect(available)) return;
    HaoGouUnwrapPanel(panel);
    NSView *document=panel.contentView;
    CGFloat chrome=panel.frame.size.height-document.frame.size.height;
    NSRect frame=panel.frame;
    frame.origin.y=NSMaxY(frame)-(naturalContentSize.height+chrome);
    frame.size.height=naturalContentSize.height+chrome;
    frame=HaoGouConstrainedFrame(frame,available);
    if (naturalContentSize.height>frame.size.height-chrome+0.5) {
        NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:panel.contentView.bounds];
        scroll.hasVerticalScroller=YES;
        scroll.scrollerStyle=NSScrollerStyleOverlay;
        scroll.drawsBackground=NO;
        scroll.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
        panel.contentView=scroll;
        document.autoresizingMask=NSViewNotSizable;
        document.frame=NSMakeRect(0,0,naturalContentSize.width,naturalContentSize.height);
        scroll.documentView=document;
        [panel setFrame:frame display:YES];
        [scroll.contentView scrollToPoint:NSMakePoint(0,MAX(0,naturalContentSize.height-scroll.contentSize.height))];
        [scroll reflectScrolledClipView:scroll.contentView];
        objc_setAssociatedObject(panel,&ScrollViewKey,scroll,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        [panel setFrame:frame display:YES];
        document.frame=NSMakeRect(0,0,naturalContentSize.width,naturalContentSize.height);
    }
}
