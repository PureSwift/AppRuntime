import Testing
import DynamicAudio
import DynamicRuntime
import RuntimeABI

/// The contracts as the guest declares them, and the values it builds
/// itself. The engine and streams are driven through a host in
/// `RuntimeAudioTests`.
@Suite struct DynamicAudioTests {

    func method(_ descriptor: ContractDescriptor, _ key: String) -> MethodDescriptor? {
        descriptor.methods.first { $0.key == key }
    }

    // MARK: Contracts

    @Test func theOutputRequiresAudio() {
        let output = AudioOutputProxy.descriptor
        #expect(output.name == "org.pureswift.audio.Output")
        #expect(output.capability == .audio)
        #expect(method(output, "make:")?.kind == .constructor)
        #expect(method(output, "load:path:streaming:callback:")?.signature == Signature("(IOZO)V"))
        #expect(method(output, "decode:streaming:callback:")?.signature == Signature("(OZO)V"))
        #expect(method(output, "play:volume:pan:rate:loops:")?.signature == Signature("(OFFFI)O"))
        #expect(method(output, "makeStream:channels:")?.signature == Signature("(II)O"))
        #expect(output.methods.count == 9)

        let delegate = AudioOutputDelegateProxy.descriptor
        #expect(delegate.name == "org.pureswift.audio.OutputDelegate" && delegate.kind == .callback)
        #expect(method(delegate, "didFinish:")?.signature == Signature("(I)V"))
        let load = SoundLoadCallbackProxy.descriptor
        #expect(method(load, "didLoad:")?.signature == Signature("(O)V"))
    }

    @Test func soundsVoicesAndStreamsNeedNoCapability() {
        let descriptors = [SoundProxy.descriptor, VoiceProxy.descriptor, AudioStreamProxy.descriptor, AudioStreamDelegateProxy.descriptor]
        #expect(descriptors.map(\.name) == ["org.pureswift.audio.Sound", "org.pureswift.audio.Voice", "org.pureswift.audio.Stream", "org.pureswift.audio.StreamDelegate"])
        #expect(descriptors.allSatisfy { $0.capability == nil })
        #expect(method(VoiceProxy.descriptor, "setPan:")?.signature == Signature("(F)V"))
        #expect(method(AudioStreamProxy.descriptor, "write:")?.signature == Signature("(O)I"))
        #expect(method(AudioStreamDelegateProxy.descriptor, "needsFrames:")?.signature == Signature("(I)V"))
        let all = [AudioOutputProxy.descriptor, AudioOutputDelegateProxy.descriptor, SoundLoadCallbackProxy.descriptor] + descriptors
        #expect(ContractMetadata.decode(all.flatMap(ContractMetadata.encode)) == all)
    }

    // MARK: Values

    @Test func buffersAreLittleEndianWholeFrames() {
        var buffer = PCMBuffer(channels: 2)
        buffer.append(1)
        buffer.append(-1)
        buffer.append(0x1234)
        #expect(buffer.frames == 1)
        #expect(buffer.bytes == [1, 0, 0xFF, 0xFF])
        #expect(PCMBuffer(channels: 5).channels == 2)
        #expect(PCMBuffer(channels: 0, samples: [0x7FFF]).bytes == [0xFF, 0x7F])
    }

    @Test func statesAndErrorsKeepTheirValues() {
        #expect([AudioOutputState.running, .suspended, .interrupted, .unavailable].map(\.rawValue) == [0, 1, 2, 3])
        #expect([AudioError.notFound, .unsupportedFormat, .unavailable, .invalidArgument, .cancelled].map(\.rawValue) == [1, 2, 3, 4, 5])
    }
}
