#import "input_core_adapter.h"

int main(void) {
    @autoreleasepool {
        NSError *error=nil;
        BOOL rejected=[HaoGouInputCore attachWithError:&error]==nil && error.code==HaoGouCoreUnavailable;
        puts(rejected?"{\"unsupported_host_rejected\":true}":"{\"unsupported_host_rejected\":false}");
        return rejected?0:1;
    }
}
