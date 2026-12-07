import DynamicRuntime

/// A sound playing. Releasing it doesn't stop it: a one-shot effect needs
/// no bookkeeping. `stop()` is the only way to end one that loops forever.
@DynamicRuntime("org.pureswift.audio.Voice")
public protocol Voice: AnyObject {

    /// What `AudioOutputDelegate.didFinish` names it by, unique while it
    /// plays.
    func identifier() -> Int32

    func isPlaying() -> Bool

    func setPaused(_ paused: Bool)

    /// 0…1.
    func setVolume(_ volume: Float)

    /// −1 left … 1 right. A mono sound is placed, a stereo one balanced.
    func setPan(_ pan: Float)

    /// 0.5…2: speed and pitch together.
    func setRate(_ rate: Float)

    /// Ends it now; `didFinish` follows.
    func stop()
}
