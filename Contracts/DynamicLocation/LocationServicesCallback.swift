import DynamicRuntime

/// The answer to `LocationManager.isLocationServicesEnabled(_:)`. The host
/// calls it once, on the main thread, when it knows: Core Location is asked
/// off the main thread, GeoClue over D-Bus.
@DynamicCallback("org.pureswift.location.ServicesCallback")
public protocol LocationServicesCallback: AnyObject {

    func didGetServicesEnabled(_ enabled: Bool)
}
