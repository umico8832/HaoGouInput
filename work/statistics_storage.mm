#import "statistics_storage.h"

BOOL HaoGouSaveStatistics(NSDictionary *snapshot, NSString *path, NSError **error) {
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:snapshot
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    return data && [data writeToFile:path options:NSDataWritingAtomic error:error];
}
