#import <Foundation/Foundation.h>

NSString *HaoGouTestSandboxProfile(NSString *base);
void HaoGouTestSandboxReady(void);

@interface HaoGouTestIsolation : NSObject
+ (NSDictionary *)status;
@end
