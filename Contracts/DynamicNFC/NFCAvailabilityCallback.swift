import DynamicRuntime

/// The answer to `NFCReader.availability(_:)`. The host calls it once, on
/// the main thread, when it knows: at once where the platform answers
/// synchronously (iOS, Android), after asking neard on Linux.
@DynamicCallback("org.pureswift.nfc.AvailabilityCallback")
public protocol NFCAvailabilityCallback: AnyObject {

    /// An `NFCAvailability` raw value.
    func didGetAvailability(_ availability: Int32)
}
