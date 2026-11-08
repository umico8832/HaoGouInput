#import "engine_learning_probe.h"
#import "input_core_adapter.h"

static NSString *const kLearningInput = @"nihao";
static NSString *const kLearningTarget = @"倪浩";
static const NSUInteger kLearningIterations = 30;

static NSDictionary<NSString *, id> *Failure(NSString *phase, NSString *step, NSError *error) {
    return @{
        @"phase": phase,
        @"passed": @NO,
        @"step": step,
        @"error_domain": error.domain ?: @"",
        @"error_code": @(error.code),
    };
}

static NSArray<NSString *> *Candidates(HaoGouInputCore *core, NSError **error) {
    if (![core resetWithError:error]) return nil;
    if (![core appendInput:kLearningInput error:error]) return nil;
    return [core candidatesWithError:error];
}

static NSNumber *RankOfTarget(NSArray<NSString *> *candidates) {
    NSUInteger rank = [candidates indexOfObject:kLearningTarget];
    return rank == NSNotFound ? nil : @(rank);
}

NSDictionary<NSString *, id> *HaoGouProbeLearning(HaoGouInputCore *core, NSString *phase) {
    if (!NSThread.isMainThread) {
        return @{
            @"phase": phase ?: @"",
            @"passed": @NO,
            @"step": @"thread",
            @"error_domain": HaoGouCoreErrorDomain,
            @"error_code": @(HaoGouCoreWrongThread),
        };
    }
    if (![phase isKindOfClass:NSString.class] ||
        ![@[@"observe", @"train_without_save", @"train_and_save", @"save_only", @"restart"] containsObject:phase]) {
        return @{@"phase": phase ?: @"", @"passed": @NO, @"step": @"phase",
                 @"error_domain": HaoGouCoreErrorDomain, @"error_code": @(HaoGouCoreInputRejected)};
    }

    NSError *error = nil;
    NSArray<NSString *> *before = Candidates(core, &error);
    if (!before) return Failure(phase, @"initial_candidates", error);
    NSNumber *rankBefore = RankOfTarget(before);
    if (!rankBefore) {
        return @{@"phase": phase, @"passed": @NO, @"step": @"target_missing",
                 @"candidate_count": @(before.count)};
    }

    NSMutableDictionary<NSString *, id> *result = [@{
        @"phase": phase,
        @"synthetic_input": kLearningInput,
        @"synthetic_target": kLearningTarget,
        @"candidate_count_before": @(before.count),
        @"rank_before": rankBefore,
        @"learn_invoked": @NO,
        @"save_invoked": @NO,
    } mutableCopy];

    if ([phase isEqualToString:@"restart"]) {
        result[@"passed"] = @YES;
        result[@"rank_after"] = rankBefore;
        return result;
    }

    if ([phase isEqualToString:@"save_only"]) {
        if (![core saveLearningWithError:&error]) return Failure(phase, @"save", error);
        result[@"save_invoked"] = @YES;
        result[@"rank_after"] = rankBefore;
        result[@"passed"] = @YES;
        return result;
    }

    NSUInteger lessons = [phase isEqualToString:@"observe"] ? 1 : kLearningIterations;
    for (NSUInteger lesson = 0; lesson < lessons; lesson++) {
        NSArray<NSString *> *candidates = lesson == 0 ? before : Candidates(core, &error);
        if (!candidates) return Failure(phase, @"lesson_candidates", error);
        NSUInteger index = [candidates indexOfObject:kLearningTarget];
        if (index == NSNotFound) {
            return @{@"phase": phase, @"passed": @NO, @"step": @"target_missing_during_lesson",
                     @"lesson": @(lesson), @"candidate_count": @(candidates.count)};
        }
        NSString *committed = [core selectCandidateAtIndex:index error:&error];
        if (!committed || ![committed isEqualToString:kLearningTarget]) {
            return Failure(phase, @"select", error);
        }
        if (![phase isEqualToString:@"observe"]) {
            if (![core learnSelectionWithError:&error]) return Failure(phase, @"learn", error);
            result[@"learn_invoked"] = @YES;
        }
    }

    if ([phase isEqualToString:@"train_and_save"]) {
        if (![core saveLearningWithError:&error]) return Failure(phase, @"save", error);
        result[@"save_invoked"] = @YES;
    }

    NSArray<NSString *> *after = Candidates(core, &error);
    if (!after) return Failure(phase, @"final_candidates", error);
    NSNumber *rankAfter = RankOfTarget(after);
    if (!rankAfter) {
        return @{@"phase": phase, @"passed": @NO, @"step": @"target_missing_after",
                 @"candidate_count": @(after.count)};
    }
    result[@"lessons"] = @(lessons);
    result[@"candidate_count_after"] = @(after.count);
    result[@"rank_after"] = rankAfter;
    result[@"passed"] = @YES;
    return result;
}
