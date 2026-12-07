import DynamicRuntime

/// A loaded sound, decoded by the host and resampled to its output's rate.
/// Releasing it frees it once its voices finish.
@DynamicRuntime("org.pureswift.audio.Sound")
public protocol Sound: AnyObject {

    /// What the host knows it by when it's played: unique while it lives.
    func identifier() -> Int32

    /// Seconds.
    func duration() -> Double

    func channels() -> Int32

    /// Whether it decodes as it plays: then one voice at a time plays it.
    func isStreaming() -> Bool
}
