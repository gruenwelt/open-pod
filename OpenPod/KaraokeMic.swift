import AVFoundation
import Combine

// Keep pitch estimation off the audio callback. At most one analysis is in flight.
private final class VoiceAnalyzer: @unchecked Sendable {
    private let gate = DispatchSemaphore(value:1)
    private let queue = DispatchQueue(label:"OpenPod.Karaoke.pitch",qos:.userInitiated)
    func tap(split:Bool, deliver:@escaping @Sendable ([VocalReading])->Void) -> AVAudioNodeTapBlock {
        { [self] buffer,_ in
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0,
                  buffer.format.channelCount >= (split ? 2 : 1), !buffer.format.isInterleaved,
                  gate.wait(timeout:.now()) == .success else { return }
            let rate = buffer.format.sampleRate
            let count = min(Int(buffer.frameLength),Int(rate*0.06))
            let inputs = (0..<(split ? 2 : 1)).map {
                Array(UnsafeBufferPointer(start:channels[$0],count:count))
            }
            queue.async { [self] in
                defer { gate.signal() }
                deliver(inputs.map { VocalReading.measure($0,rate:rate) })
            }
        }
    }
}

@MainActor final class KaraokeMic: ObservableObject {
    @Published private(set) var readings = [VocalReading]()
    @Published private(set) var running = false
    @Published private(set) var requesting = false
    @Published private(set) var stereoUSB = false
    @Published private(set) var split = false
    @Published private(set) var error = ""
    @Published private(set) var echoCancelled = false
    private var engine: AVAudioEngine?
    private var generation = UUID()
    private var lastReading = Date.distantPast
    private let session = AVAudioSession.sharedInstance()
    private var ownsSession = false
    var fresh:Bool { running && lastReading.timeIntervalSinceNow > -0.35 }

    func start(split requested:Bool = false) async {
        guard !requesting else { return }
        if running { stop() }
        error = ""
        let token = UUID()
        generation = token
        requesting = true
        let permitted = await AVAudioApplication.requestRecordPermission()
        guard token == generation else { return }
        requesting = false
        guard permitted else {
            error = "Enable microphone access in Settings to use pitch and level meters."
            return
        }
        do {
            try session.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker])
            ownsSession = true
            try session.setActive(true)
            let usb = session.availableInputs?.first { $0.portType == .usbAudio }
            if let usb {
                try session.setPreferredInput(usb)
                if session.maximumInputNumberOfChannels >= 2 { try? session.setPreferredInputNumberOfChannels(2) }
            } else if #available(iOS 18.2, *), session.isEchoCancelledInputAvailable {
                try? session.setPrefersEchoCancelledInput(true)
                echoCancelled = session.isEchoCancelledInputEnabled
            }
            let input = AVAudioEngine()
            let node = input.inputNode
            let format = node.outputFormat(forBus:0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw ConnectionIssue("No microphone input") }
            stereoUSB = session.currentRoute.inputs.first?.portType == .usbAudio && format.channelCount >= 2
            guard !requested || stereoUSB else { throw ConnectionIssue("Two USB channels required") }
            split = requested && stereoUSB
            let tap = VoiceAnalyzer().tap(split:split) { [weak self] voices in
                Task { @MainActor [weak self] in
                    guard let self, self.running, self.generation == token else { return }
                    self.lastReading = Date()
                    self.readings = voices
                }
            }
            // No signal path from the mic to the output: no feedback or recording.
            node.installTap(onBus:0,bufferSize:2048,format:nil,block:tap)
            engine = input
            input.prepare()
            try input.start()
            running = true
        } catch {
            stop()
            self.error = "Microphone unavailable. You can still sing along."
        }
    }

    func stop() {
        generation = UUID()
        requesting = false
        running = false
        engine?.stop()
        engine?.inputNode.removeTap(onBus:0)
        engine = nil
        readings = []
        stereoUSB = false
        split = false
        echoCancelled = false
        if ownsSession {
            if #available(iOS 18.2, *) { try? session.setPrefersEchoCancelledInput(false) }
            try? session.setPreferredInput(nil)
            try? session.setCategory(.playback,mode:.default)
            ownsSession = false
        }
    }
}
