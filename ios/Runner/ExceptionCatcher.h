#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block`, catching any Objective-C `NSException` it raises rather than
/// letting it terminate the process.
///
/// Swift's own `do`/`try`/`catch` cannot see an `NSException` at all — it is
/// a completely different mechanism from a thrown `Error`, and a handful of
/// UIKit APIs still use it for conditions Apple does not always fully
/// document (`UITabBar`'s `selectedItem` setter is one; see
/// `NativeTabBarBridge.swift`'s own use of this for the real crash that
/// motivated adding it). On a pre-release OS especially, where this app is
/// already deliberately using API surface (`UITabAccessory`,
/// `UITabBarController` composited with a real `bottomAccessory`) with no
/// prior examples anywhere to check behaviour against, an exception from
/// code this app does not itself own is a real, recurring risk rather than a
/// one-off.
///
/// Returns `nil` on success. On failure, returns a description of the
/// exception (name and reason) for logging — the caller decides what, if
/// anything, to do about a failure; this function's only job is making sure
/// one is survivable at all.
NSString *_Nullable RunCatchingObjCException(void (^_Nonnull block)(void));

NS_ASSUME_NONNULL_END
