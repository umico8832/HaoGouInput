#import <Foundation/Foundation.h>

NSDictionary<NSString *,NSString *> *HaoGouReadLocalSettings(NSError **error);
BOOL HaoGouApplyLocalSettings(NSDictionary<NSString *,NSString *> *changes,NSError **error);
