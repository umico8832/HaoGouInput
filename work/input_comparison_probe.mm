#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static id Object(id receiver,const char *selector) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector));
}
static void Action(id receiver,const char *selector) {
    ((void(*)(id,SEL))objc_msgSend)(receiver,sel_registerName(selector));
}

__attribute__((constructor)) static void CompareSyntheticInput(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        NSMutableDictionary *report=[NSMutableDictionary dictionary];
        @try {
            id py=Object(Object((id)objc_getClass("ConversionEngine"),"sharedConversionEngine"),"pyEngine");
            NSMutableArray *cases=[NSMutableArray array];
            for (NSString *input in @[@"nihao",@"zhongguo",@"beijingtiananmen",@"jintiantianqihenhao",@"woaizhongguo",
                @"zhongwenshurufa",@"xi'an",@"chang'an",@"chongqing",@"yingwen",@"nihaoshijie",@"shuangpin",@"nh",@"zgrm",@"abc123",@"123",@"hello"]) {
                Action(py,"clearInput");
                Action(py,"reset");
                BOOL accepted=YES;
                for (NSUInteger i=0;i<input.length;i++) {
                    accepted &= ((BOOL(*)(id,SEL,id))objc_msgSend)(py,sel_registerName("addInput:"),[input substringWithRange:NSMakeRange(i,1)]);
                    ((void(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("convertWithHint:"),0);
                    Action(py,"updateComposingText");
                }
                id values=Object(py,"candidates");
                NSMutableArray *visible=[NSMutableArray array];
                if ([values isKindOfClass:[NSArray class]]) for (id value in values) {
                    if (visible.count==10) break;
                    if (![value isKindOfClass:[NSString class]]) @throw [NSException exceptionWithName:@"UnexpectedCandidateType" reason:nil userInfo:nil];
                    [visible addObject:value];
                }
                BOOL selected=((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(py,sel_registerName("selectCandidateAtIndex:"),0);
                NSString *committed=Object(py,"committedText");
                [cases addObject:@{@"input":input,@"accepted":@(accepted),@"candidate_count":@([values respondsToSelector:@selector(count)]?[values count]:0),
                    @"first_candidates":visible,@"selected":@(selected),@"committed":committed ?: @""}];
            }
            report[@"cases"]=cases;
            report[@"completed"]=@YES;
        } @catch (NSException *exception) {
            report[@"completed"]=@NO;
            report[@"exception_name"]=exception.name;
        }
        NSString *path=[NSString stringWithUTF8String:getenv("HAOGOU_COMPARISON_REPORT")];
        [[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
    });
}
