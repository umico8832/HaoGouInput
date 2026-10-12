#import <AppKit/AppKit.h>

NSRect HaoGouConstrainedFrame(NSRect frame, NSRect available);
void HaoGouFitNumber(NSTextField *field, NSString *text);
void HaoGouFitPanel(NSWindow *panel, NSSize naturalContentSize, NSRect available);
void HaoGouUnwrapPanel(NSWindow *panel);
