import UIKit

/// Prevents auto-lock while a session is actively recording. A locked
/// screen doesn't stop background audio capture (that's what `UIBackgroundModes:
/// audio` is for), but we still disable idle lock during active sessions so
/// the level meter and connection status stay glanceable without the user
/// having to unlock mid-shoot, and so the phone doesn't lock at the exact
/// moment they glance down to check it's still running.
///
/// Deliberately a tiny, single-purpose type rather than inlined at call
/// sites: `isIdleTimerDisabled` is global mutable state on `UIApplication`,
/// and having exactly one place that touches it makes it easy to reason
/// about who last set it and to guarantee it's always reset to `false` when
/// a session ends (an app that leaves the idle timer disabled after the
/// user stops recording is a battery-drain bug waiting to happen).
@MainActor
enum IdleTimerManager {
    static func sessionDidStart() {
        UIApplication.shared.isIdleTimerDisabled = true
    }

    static func sessionDidEnd() {
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
