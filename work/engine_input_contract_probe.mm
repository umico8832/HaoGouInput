#import "engine_input_contract_probe.h"
#import "input_core_adapter.h"
#import <objc/message.h>
#import <objc/runtime.h>

namespace {

BOOL Require(BOOL condition, NSString *reason, NSMutableDictionary *report) {
    if (condition) return YES;
    report[@"failure"] = reason;
    return NO;
}

id Object(id receiver, const char *selector) {
    return ((id (*)(id, SEL))objc_msgSend)(receiver, sel_registerName(selector));
}

BOOL NativeBool(id receiver, const char *selector) {
    return ((BOOL (*)(id, SEL))objc_msgSend)(receiver, sel_registerName(selector));
}

BOOL BooleanAt(id receiver, const char *selector, NSUInteger value) {
    return ((BOOL (*)(id, SEL, NSUInteger))objc_msgSend)(receiver, sel_registerName(selector), value);
}

void Action(id receiver, const char *selector) {
    ((void (*)(id, SEL))objc_msgSend)(receiver, sel_registerName(selector));
}

void ActionAt(id receiver, const char *selector, NSUInteger value) {
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(receiver, sel_registerName(selector), value);
}

NSUInteger Integer(id receiver, const char *selector) {
    return ((NSUInteger (*)(id, SEL))objc_msgSend)(receiver, sel_registerName(selector));
}

id ObjectAt(id receiver, const char *selector, NSUInteger value) {
    return ((id (*)(id, SEL, NSUInteger))objc_msgSend)(receiver, sel_registerName(selector), value);
}

BOOL CheckMethod(Class cls, const char *selector, const char *encoding, NSMutableDictionary *report) {
    Method method = class_getInstanceMethod(cls, sel_registerName(selector));
    if (!method || strcmp(method_getTypeEncoding(method), encoding) != 0) {
        report[@"failure"] = [NSString stringWithFormat:@"unsupported native selector %s", selector];
        return NO;
    }
    return YES;
}

BOOL ResetAndAppend(HaoGouInputCore *core, NSString *input, NSError **error) {
    return [core resetWithError:error] && [core appendInput:input error:error];
}

NSArray<NSString *> *Snapshot(HaoGouInputCore *core, NSError **error) {
    NSArray<NSString *> *values = [core candidatesWithError:error];
    return values ? [values copy] : nil;
}

NSDictionary *PageState(id engine) {
    id page = Object(engine, "getCandidatesInCurPage");
    NSMutableArray *items = [NSMutableArray array];
    if ([page isKindOfClass:NSArray.class]) for (id item in page) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        id index = item[@"index"], candidate = item[@"candidate"];
        if ([index isKindOfClass:NSString.class] && [candidate isKindOfClass:NSString.class])
            [items addObject:@{ @"index": index, @"candidate": candidate }];
    }
    return @{
        @"page_down_enabled": @(NativeBool(engine, "enablePageDown")),
        @"page_down_for_session": @(NativeBool(engine, "isPageDownForSession")),
        @"page_turning": @(NativeBool(engine, "pageTurning")),
        @"scroll_candidate_state": @(NativeBool(engine, "currentScrollCandiState")),
        @"current_line": @(Integer(engine, "currentLine")),
        @"page_size": @(Integer(engine, "candPageSize")),
        @"page": items,
    };
}

BOOL SamePage(NSDictionary *left, NSDictionary *right) {
    return [left[@"current_line"] isEqual:right[@"current_line"]] &&
        [left[@"page"] isEqual:right[@"page"]];
}

BOOL PageIndexesIncrease(NSDictionary *before, NSDictionary *after) {
    NSArray *left = before[@"page"], *right = after[@"page"];
    if (!left.count || !right.count) return NO;
    return [right.firstObject[@"index"] integerValue] > [left.firstObject[@"index"] integerValue];
}

NSArray *NativeCandidateEntries(id engine, Ivar candidatesIvar) {
    id candidates = object_getIvar(engine, candidatesIvar);
    return [candidates isKindOfClass:NSArray.class] ? candidates : nil;
}

NSDictionary *IvarSchema(Class cls, NSArray<NSString *> *names) {
    NSMutableDictionary *schema = [NSMutableDictionary dictionary];
    for (NSString *name in names) {
        Ivar ivar = class_getInstanceVariable(cls, name.UTF8String);
        const char *type = ivar ? ivar_getTypeEncoding(ivar) : nullptr;
        schema[name] = ivar ? @{ @"offset": @(ivar_getOffset(ivar)), @"type": type ? @(type) : @"" } : @{};
    }
    return schema;
}

}

NSDictionary<NSString *, id> *HaoGouProbeInputContract(HaoGouInputCore *core) {
    NSMutableDictionary *report = [@{
        @"passed": @NO,
        @"scope": @"main-thread isolated engine contract probe; no keyboard events, notifications, windows, or learning save",
        @"cases": [NSMutableDictionary dictionary],
        @"facts": [NSMutableDictionary dictionary],
    } mutableCopy];
    NSMutableDictionary *cases = report[@"cases"];
    NSMutableDictionary *facts = report[@"facts"];

    @try {
        if (!Require(NSThread.isMainThread, @"probe must run on the main thread", report) ||
            !Require(core != nil, @"input core is required", report)) return report;

        Class conversion = objc_getClass("ConversionEngine");
        Class pyClass = objc_getClass("SGPyConversionEngine");
        if (!Require(conversion && pyClass, @"native conversion classes are unavailable", report) ||
            !Require(class_getClassMethod(conversion, sel_registerName("sharedConversionEngine")) != nil,
                     @"ConversionEngine singleton is unavailable", report)) return report;
        facts[@"runtime_ivar_schema"] = IvarSchema(pyClass, @[@"_candidatesArray", @"_candEntries", @"_selectedCandidates",
            @"_fullRawInputText", @"_realComposingText"]);
        const struct { const char *selector; const char *encoding; } contract[] = {
            {"clearInput", "v16@0:8"}, {"reset", "v16@0:8"},
            {"addInput:", "B24@0:8@16"}, {"convertWithHint:", "v24@0:8Q16"},
            {"updateComposingText", "v16@0:8"}, {"candidates", "@16@0:8"},
            {"selectCandidateAtIndex:", "B24@0:8Q16"}, {"committedText", "@16@0:8"},
            {"deleteBackward", "v16@0:8"}, {"rawInput", "@16@0:8"},
            {"realComposingText", "@16@0:8"}, {"hasInput", "B16@0:8"},
            {"isHalfSelected", "B16@0:8"},
            {"pageUp", "B16@0:8"}, {"pageDown", "B16@0:8"},
            {"getCandidatesInCurPage", "@16@0:8"}, {"currentLine", "q16@0:8"},
            {"currentScrollCandiState", "B16@0:8"}, {"enablePageDown", "B16@0:8"},
            {"isPageDownForSession", "B16@0:8"}, {"pageTurning", "B16@0:8"},
            {"candPageSize", "Q16@0:8"}, {"setPageSize:", "v24@0:8Q16"},
        };
        for (const auto &item : contract) if (!CheckMethod(pyClass, item.selector, item.encoding, report)) return report;
        Class candidateClass = objc_getClass("SGCandidate");
        Class entryClass = objc_getClass("SGCandidateEntry");
        if (!Require(candidateClass && entryClass && CheckMethod(candidateClass, "entry", "@16@0:8", report) &&
                     CheckMethod(candidateClass, "showCandidate", "@16@0:8", report) &&
                     CheckMethod(entryClass, "usedCompLength", "q16@0:8", report),
                     @"native candidate metadata contract is unavailable", report)) return report;
        Ivar candidatesIvar = class_getInstanceVariable(pyClass, "_candidatesArray");
        const char *candidateType = candidatesIvar ? ivar_getTypeEncoding(candidatesIvar) : nullptr;
        if (!Require(candidatesIvar && candidateType && strcmp(candidateType, "@\"NSMutableArray\"") == 0,
                     @"native candidate display storage does not match the pinned ABI", report)) return report;
        id engine = Object(Object((id)conversion, "sharedConversionEngine"), "pyEngine");
        if (!Require([engine isKindOfClass:pyClass], @"native pinyin engine is unavailable", report)) return report;
        facts[@"native_engine_class"] = NSStringFromClass([engine class]);
        facts[@"abi_verified_selectors"] = @(sizeof(contract) / sizeof(contract[0]));

        NSError *error = nil;
        if (!Require(ResetAndAppend(core, @"zhongguo", &error), error.localizedDescription ?: @"incremental seed rejected", report)) return report;
        NSArray *prefixCandidates = Snapshot(core, &error);
        if (!Require(prefixCandidates != nil, error.localizedDescription ?: @"prefix snapshot unavailable", report)) return report;
        NSString *prefixRaw = [Object(engine, "rawInput") copy] ?: @"";
        NSString *prefixComposing = [Object(engine, "realComposingText") copy] ?: @"";
        if (!Require([core appendInput:@"renmin" error:&error], error.localizedDescription ?: @"incremental suffix rejected", report)) return report;
        NSArray *fullCandidates = Snapshot(core, &error);
        if (!Require(fullCandidates != nil, error.localizedDescription ?: @"full snapshot unavailable", report)) return report;
        NSString *fullRaw = [Object(engine, "rawInput") copy] ?: @"";
        cases[@"incremental_input"] = @{
            @"prefix_raw": prefixRaw, @"prefix_composing": prefixComposing,
            @"prefix_candidate_count": @(prefixCandidates.count), @"full_raw": fullRaw,
            @"full_candidate_count": @(fullCandidates.count),
            @"has_input_after_append": @(NativeBool(engine, "hasInput")),
        };
        if (!Require(fullRaw.length >= prefixRaw.length, @"raw composition regressed after append", report)) return report;

        NSArray *stableA = Snapshot(core, &error);
        NSArray *stableB = Snapshot(core, &error);
        if (!Require(stableA && [stableA isEqual:stableB], @"candidate snapshot is not stable without input", report)) return report;
        cases[@"candidate_snapshot"] = @{ @"stable": @YES, @"count": @(stableA.count) };

        NSUInteger invalidIndex = stableA.count ? stableA.count : 1;
        NSString *invalidCommit = [core selectCandidateAtIndex:invalidIndex error:&error];
        NSInteger selectionErrorCode = error.code;
        NSArray *afterInvalid = Snapshot(core, &error);
        if (!Require(invalidCommit == nil && selectionErrorCode == HaoGouCoreCandidateOutOfRange && [stableA isEqual:afterInvalid],
                     @"out-of-range selection changed composition or did not fail", report)) return report;
        cases[@"selection_bounds"] = @{ @"invalid_index": @(invalidIndex), @"error_code": @(selectionErrorCode), @"composition_preserved": @YES };

        NSString *beforeSelectRaw = [Object(engine, "rawInput") copy] ?: @"";
        BOOL nativeSelectionReturn = stableA.count ? BooleanAt(engine, "selectCandidateAtIndex:", 0) : NO;
        NSString *committed = [Object(engine, "committedText") copy] ?: @"";
        NSString *afterSelectRaw = [Object(engine, "rawInput") copy] ?: @"";
        NSString *afterSelectComposing = [Object(engine, "realComposingText") copy] ?: @"";
        if (!Require(stableA.count == 0 || committed.length > 0, @"native candidate selection produced no committed text", report)) return report;
        cases[@"selection_result"] = @{
            @"candidate_count": @(stableA.count), @"committed_text": committed ?: @"",
            @"native_return": @(nativeSelectionReturn),
            @"raw_before": beforeSelectRaw, @"raw_after": afterSelectRaw,
            @"composing_after": afterSelectComposing,
            @"residual_composition": @(NativeBool(engine, "hasInput")),
        };

        if (!Require(ResetAndAppend(core, @"zhongguox", &error), error.localizedDescription ?: @"backspace seed rejected", report) ||
            !Require([core deleteBackwardWithError:&error], error.localizedDescription ?: @"delete backward failed", report)) return report;
        NSArray *afterDelete = Snapshot(core, &error);
        if (!Require(ResetAndAppend(core, @"zhongguo", &error), error.localizedDescription ?: @"backspace comparison seed rejected", report)) return report;
        NSArray *expectedAfterDelete = Snapshot(core, &error);
        if (!Require(afterDelete && [afterDelete isEqual:expectedAfterDelete], @"delete backward did not restore the prefix candidate state", report)) return report;
        cases[@"delete_backward"] = @{ @"restores_prefix_candidates": @YES, @"candidate_count": @(afterDelete.count) };

        NSDictionary *partialCase = nil, *completeCase = nil;
        for (NSString *input in @[@"zhongguorenmin", @"jintiantianqihenhao", @"beijingtiananmen"]) {
            error = nil;
            if (!ResetAndAppend(core, input, &error)) continue;
            NSArray *entries = NativeCandidateEntries(engine, candidatesIvar);
            if (!Require(entries != nil, @"native candidate display storage is not an array at runtime", report)) return report;
            NSUInteger rawLength = [Object(engine, "rawInput") length];
            for (NSUInteger index = 0; index < MIN(entries.count, 12); index++) {
                id candidate = ObjectAt(entries, "objectAtIndexedSubscript:", index);
                id entry = [candidate isKindOfClass:candidateClass] ? Object(candidate, "entry") : nil;
                if (![entry isKindOfClass:entryClass]) continue;
                NSUInteger used = Integer(entry, "usedCompLength");
                BOOL partial = used > 0 && used < rawLength;
                BOOL complete = used == rawLength;
                if ((!partial || partialCase) && (!complete || completeCase)) continue;
                NSString *display = [Object(candidate, "showCandidate") copy] ?: @"";
                BOOL nativeReturn = BooleanAt(engine, "selectCandidateAtIndex:", index);
                NSString *selected = [Object(engine, "committedText") copy] ?: @"";
                NSDictionary *sample = @{
                    @"input": input, @"candidate_index": @(index), @"candidate": display,
                    @"used_composition_length": @(used), @"raw_input_length": @(rawLength),
                    @"native_return": @(nativeReturn), @"committed_text": selected,
                    @"selected_candidate_state": @(NativeBool(engine, "isHalfSelected")),
                };
                if (!selected.length) continue;
                if (partial) {
                    NSError *resetError = nil;
                    BOOL reset = [core resetWithError:&resetError];
                    NSMutableDictionary *withCleanup = [sample mutableCopy];
                    withCleanup[@"explicit_reset_after_partial"] = @(reset && !NativeBool(engine, "hasInput"));
                    partialCase = withCleanup;
                }
                if (complete) completeCase = sample;
                break;
            }
            if (partialCase && completeCase) break;
        }
        if (!Require(partialCase && completeCase, @"bounded candidate metadata search did not yield both partial and complete selections", report)) return report;
        cases[@"partial_commit"] = partialCase;
        cases[@"complete_commit"] = completeCase;

        NSUInteger originalPageSize = Integer(engine, "candPageSize");
        ActionAt(engine, "setPageSize:", 3);
        NSString *paginationInput = nil;
        for (NSString *input in @[@"shi", @"zhong", @"de", @"yi", @"ren", @"wo"]) {
            error = nil;
            if (!ResetAndAppend(core, input, &error)) continue;
            if ([Snapshot(core, &error) count] > 3) { paginationInput = input; break; }
        }
        if (!Require(paginationInput != nil, @"no bounded pagination seed produced more than one three-item page", report)) return report;
        NSDictionary *beforePage = PageState(engine);
        BOOL down = NativeBool(engine, "pageDown");
        NSDictionary *afterPage = PageState(engine);
        BOOL up = down ? NativeBool(engine, "pageUp") : NO;
        NSDictionary *restoredPage = PageState(engine);
        ActionAt(engine, "setPageSize:", originalPageSize);
        cases[@"pagination"] = @{
            @"input": paginationInput, @"before": beforePage, @"page_down_returned": @(down), @"after": afterPage,
            @"page_up_returned": @(up), @"after_page_up": restoredPage,
        };
        if (!Require(down && up && PageIndexesIncrease(beforePage, afterPage) && SamePage(beforePage, restoredPage),
                     @"page turn did not advance absolute indexes and restore the original page", report)) return report;

        NSString *oversized = [@"z" stringByPaddingToLength:96 withString:@"z" startingAtIndex:0];
        error = nil;
        BOOL accepted = [core resetWithError:&error] && [core appendInput:oversized error:&error];
        BOOL retained = NativeBool(engine, "hasInput") || [Object(engine, "rawInput") length] > 0;
        cases[@"length_limit_observation"] = @{ @"accepted": @(accepted), @"error_code": @(error.code), @"retained": @(retained),
            @"raw_length": @([Object(engine, "rawInput") length]) };
        error = nil;
        if (!Require([core resetWithError:&error], error.localizedDescription ?: @"final reset failed", report) ||
            !Require(!NativeBool(engine, "hasInput") && [Object(engine, "rawInput") length] == 0,
                     @"reset did not clear native composition", report)) return report;
        cases[@"reset"] = @{ @"clears_native_composition": @YES };

        report[@"passed"] = @YES;
    } @catch (NSException *exception) {
        report[@"failure"] = exception.reason ?: exception.name;
    }
    return report;
}
