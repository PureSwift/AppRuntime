import DynamicAudio
import DynamicRuntime
import RuntimeABI
import RuntimeHost

/// The audio module: the output, its sounds, voices and streams, and their
/// callbacks.
public enum HostAudioModule: HostModule {

    public static var contracts: [ContractDescriptor] {
        [
            AudioOutputProxy.descriptor, AudioOutputDelegateProxy.descriptor, SoundLoadCallbackProxy.descriptor,
            SoundProxy.descriptor, VoiceProxy.descriptor, AudioStreamProxy.descriptor, AudioStreamDelegateProxy.descriptor,
        ]
    }

    public static func register(in registrar: some ContractRegistrar) {
        AudioOutputProxy.register(HostAudioOutput.self, in: registrar)
        AudioOutputDelegateProxy.registerInterface(in: registrar)
        SoundLoadCallbackProxy.registerInterface(in: registrar)
        SoundProxy.register(HostSound.self, in: registrar)
        VoiceProxy.register(HostVoice.self, in: registrar)
        AudioStreamProxy.register(HostAudioStream.self, in: registrar)
        AudioStreamDelegateProxy.registerInterface(in: registrar)
    }

    /// No platform asks the user before an app plays sound.
    public static func permissionProviders() -> [Capability: any PermissionProvider] {
        [.audio: GrantedPermission()]
    }
}
