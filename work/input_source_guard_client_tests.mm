#import <Foundation/Foundation.h>
#import "input_source_guard_client.h"
#include <unistd.h>

int main(int argc,const char **argv) {
    @autoreleasepool {
        if (argc!=2) return 64;
        NSString *root=[NSString stringWithUTF8String:argv[1]],*source=@"dev.ht999t.inputmethod.test.pinyin";
        NSString *directory=[root stringByAppendingPathComponent:@"InputSourceGuard"],*file=[directory stringByAppendingPathComponent:@"configuration.json"];
        [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
        NSMutableDictionary *checks=[NSMutableDictionary dictionary];
        void (^check)(NSString *,BOOL)=^(NSString *name,BOOL result){if (!result) abort();checks[name]=@(result);};
        NSMutableDictionary *config=[@{@"schema":@2,@"enabled":@YES,@"excluded":@[@"com.example.Editor"],@"source":source} mutableCopy];
        void (^save)(void)=^{[[NSJSONSerialization dataWithJSONObject:config options:0 error:nil] writeToFile:file atomically:YES];};
        save();check(@"valid_owned_configuration_accepted",HaoGouGuardConfigurationEnabled(root,source));
        config[@"schema"]=@1;config[@"applications"]=@[@"com.example.Editor"];[config removeObjectForKey:@"excluded"];save();
        check(@"legacy_schema_disabled",!HaoGouGuardConfigurationEnabled(root,source));
        config[@"schema"]=@2;[config removeObjectForKey:@"applications"];config[@"excluded"]=@[];save();
        check(@"empty_exclusions_accepted",HaoGouGuardConfigurationEnabled(root,source));
        config[@"enabled"]=@NO;save();check(@"disabled_configuration_rejected",!HaoGouGuardConfigurationEnabled(root,source));
        config[@"enabled"]=@1;save();check(@"numeric_enabled_rejected",!HaoGouGuardConfigurationEnabled(root,source));
        config[@"enabled"]=@YES;config[@"schema"]=@1.5;save();check(@"fractional_schema_rejected",!HaoGouGuardConfigurationEnabled(root,source));
        config[@"schema"]=@2;config[@"excluded"]=@[@1];save();check(@"invalid_application_type_rejected",!HaoGouGuardConfigurationEnabled(root,source));
        config[@"excluded"]=@[@"com.example.Editor",@"com.example.Editor"];save();check(@"duplicate_applications_rejected",!HaoGouGuardConfigurationEnabled(root,source));
        config[@"excluded"]=@[@"com.example.Editor"];save();
        check(@"wrong_source_rejected",!HaoGouGuardConfigurationEnabled(root,@"dev.other.source"));
        NSString *target=[root stringByAppendingPathComponent:@"synthetic-private-target"];
        [NSFileManager.defaultManager moveItemAtPath:file toPath:target error:nil];
        [NSFileManager.defaultManager createSymbolicLinkAtPath:file withDestinationPath:target error:nil];
        check(@"symlinked_configuration_rejected",!HaoGouGuardConfigurationEnabled(root,source));
        [NSFileManager.defaultManager removeItemAtPath:file error:nil];
        [[NSMutableData dataWithLength:32769] writeToFile:file atomically:YES];
        check(@"oversized_configuration_rejected",!HaoGouGuardConfigurationEnabled(root,source));
        NSDictionary *result=@{@"passed":@YES,@"checks":checks,@"scope":@"configuration startup parser with synthetic files; no helper launch"};
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
    }
    return 0;
}
