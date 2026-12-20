#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Swift cannot catch Objective-C exceptions: an NSException thrown across a
/// Swift frame skips Swift's error machinery entirely and calls
/// std::terminate() -> SIGABRT (bug_type 309, "abort() called").
///
/// Every private-API call that can hit an "unrecognized selector sent to
/// instance" (the crash LSApplicationWorkspace produced when the OS dropped a
/// selector the app performed) goes through this guard, so the worst case is
/// a returned NSError instead of a dead app.
@interface ObjCRuntimeGuard : NSObject

/// Runs `block`, catching any thrown NSException.
/// @return nil when `block` completed normally; the caught exception packed
/// into an NSError otherwise. The error is informational — callers only
/// branch on whether it is nil.
+ (nullable NSError *)catchException:(void (NS_NOESCAPE ^)(void))block;

@end

NS_ASSUME_NONNULL_END
