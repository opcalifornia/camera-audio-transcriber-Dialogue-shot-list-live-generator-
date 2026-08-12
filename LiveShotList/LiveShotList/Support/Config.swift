import Foundation

/// Reads build-time configuration that XcodeGen/Xcode substituted into
/// Info.plist from Config/Base.xcconfig + Config/Secrets.xcconfig (see
/// project.yml's `info.properties` and the `$(DEEPGRAM_API_KEY)` /
/// `$(DEEPGRAM_MODEL)` placeholders there).
///
/// The API key is never hardcoded in source and never committed — it only
/// exists in the gitignored Config/Secrets.xcconfig on your machine, and
/// gets baked into the compiled app's Info.plist at build time.
enum Config {
    /// Fails loudly and immediately rather than starting a session with a
    /// blank key and getting a confusing 401 from Deepgram mid-event. If
    /// you see this fire, you forgot to create Config/Secrets.xcconfig from
    /// the .example file (see project.yml's header comment).
    static var deepgramAPIKey: String {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "DEEPGRAM_API_KEY") as? String,
              !key.isEmpty,
              key != "REPLACE_WITH_YOUR_DEEPGRAM_API_KEY" else {
            preconditionFailure(
                "DEEPGRAM_API_KEY is missing. Copy LiveShotList/Config/Secrets.example.xcconfig " +
                "to LiveShotList/Config/Secrets.xcconfig and set your real key, then re-run xcodegen generate."
            )
        }
        return key
    }

    static var deepgramModel: String {
        (Bundle.main.object(forInfoDictionaryKey: "DEEPGRAM_MODEL") as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? "nova-3"
    }
}
