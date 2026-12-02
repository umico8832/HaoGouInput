#import <Foundation/Foundation.h>

void HaoGouOpenGuardSettings(void (^completion)(NSError *error));
void HaoGouResumeInputGuard(void);
void HaoGouEnsureInputGuard(void);
BOOL HaoGouGuardConfigurationEnabled(NSString *profile, NSString *source);
