import Foundation
import os

/// Thin wrapper over unified logging (os.Logger), not print().
///
/// Why this matters for this app specifically: the single most important
/// diagnostic fact in the whole pipeline — "what sample rate did we actually
/// get from the input device" — needs to be inspectable in Console.app after
/// the fact (plugged in post-event, or even wirelessly), not just visible in
/// an Xcode debug console that's only attached while tethered. `.notice`
/// level and above persists in the unified log store even in Release
/// builds, which `print()` does not give you.
enum Log {
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let session = Logger(subsystem: subsystem, category: "session")

    private static let subsystem = "com.opcalifornia.liveshotlist"
}
