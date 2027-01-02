import AVFoundation
import Combine

// The live path is pulled by the hardware. The analysis queue never feeds playback.
final class VocalMonitor {
    private let inputMix = AVAudioMixerNode()
    private let filter = AVAudioUnitEQ(numberOfBands:1)
    private let room = AVAudioUnitReverb()
    private let limiter = AVAudioUnitEffect(audioComponentDescription:AudioComponentDescription(
        componentType:kAudioUnitType_Effect, componentSubType:kAudioUnitSubType_PeakLimiter,
        componentManufacturer:kAudioUnitManufacturer_Apple, componentFlags:0, componentFlagsMask:0))
    private let output: AVAudioMixerNode

    init(engine:AVAudioEngine, source:AVAudioNode, format:AVAudioFormat) throws {
        guard format.channelCount > 0, format.sampleRate > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate:format.sampleRate,channels:1)
        else { throw ConnectionIssue("Invalid microphone format") }
        output = engine.mainMixerNode
        output.outputVolume = 0
        inputMix.outputVolume = 0
        filter.bands[0].filterType = .highPass
        filter.bands[0].frequency = 90
        filter.bands[0].bypass = false
        filter.globalGain = 21
        room.loadFactoryPreset(.smallRoom)
        room.wetDryMix = 0
        for node in [inputMix, filter, room, limiter] as [AVAudioNode] { engine.attach(node) }
        engine.connect(source,to:inputMix,format:format)
        // Sum the two receiver channels for monitoring. Scoring uses the unmodified input.
        engine.connect(inputMix,to:filter,format:mono)
        engine.connect(filter,to:room,format:mono)
        engine.connect(room,to:limiter,format:mono)
        engine.connect(limiter,to:output,format:mono)
    }

    func set(level:Float, reverb:Float, speaker:Bool, echoCancelled:Bool) {
        let volume = min(1,max(0,level))
        if volume == 0 { output.outputVolume = 0 }
        inputMix.outputVolume = volume
        room.wetDryMix = 25 * min(1,max(0,reverb))
        let ceiling:Float = speaker ? (echoCancelled ? 0.42 : 0.22) : 0.55
        if volume > 0 { output.outputVolume = ceiling }
    }
}

// Detect a loud, sustained near-sinusoid. Ignore ordinary pitched vocals and
// short consonants. The peak limiter stays in the graph even between measurements.
struct FeedbackGuard {
    private var last = 0.0
    private var count = 0

    static func tone(_ samples:[Float], rate:Double) -> Double {
        guard rate >= 8000, samples.count >= 128 else { return 0 }
        var first = 0.0, last = 0.0, energy = 0.0
        var crossings = 0
        for i in samples.indices {
            let x = Double(samples[i])
            energy += x*x
            if i > 0, samples[i-1] < 0, x >= 0 {
                last = Double(i) - x / (x - Double(samples[i-1]))
                if crossings == 0 { first = last }
                crossings += 1
            }
        }
        let length = Double(samples.count)
        guard energy > length * 0.0016, crossings >= 4, last > first else { return 0 }
        let hz = Double(crossings-1) * rate / (last-first)
        guard hz > 380, hz < min(rate*0.47,12000) else { return 0 }
        let step = hz * 2 * Double.pi / rate
        var real = 0.0, imag = 0.0
        for i in samples.indices {
            real += Double(samples[i]) * cos(step * Double(i))
            imag += Double(samples[i]) * sin(step * Double(i))
        }
        let purity = 2 * (real*real + imag*imag) / (energy*length)
        return purity > 0.86 ? hz : 0
    }

    mutating func triggered(_ hz:Double) -> Bool {
        count = hz > 0 && abs(hz-last) < 0.02*hz ? count+1 : (hz > 0 ? 1 : 0)
        last = hz
        return count >= (hz > 900 ? 2 : 4)
    }
}

// Keep pitch estimation off the audio callback. At most one analysis is in flight.
private final class VoiceAnalyzer: @unchecked Sendable {
    private let gate = DispatchSemaphore(value:1)
    private let queue = DispatchQueue(label:"OpenPod.Karaoke.pitch",qos:.userInitiated)
    func tap(split:Bool, deliver:@escaping @Sendable ([VocalReading], Double)->Void) -> AVAudioNodeTapBlock {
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
                let tone = inputs.map { FeedbackGuard.tone($0,rate:rate) }.max() ?? 0
                deliver(inputs.map { VocalReading.measure($0,rate:rate) },tone)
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
    @Published private(set) var monitoring = false
    @Published private(set) var speaker = false
    @Published private(set) var feedbackMuted = false
    @Published private(set) var outputName = ""
    @Published private(set) var bufferMS = 0
    @Published var voiceVolume:Float = 0.35 { didSet { applyMonitor() } }
    @Published var reverb:Float = 0 { didSet { applyMonitor() } }

    private var engine: AVAudioEngine?
    private var monitor: VocalMonitor?
    private var feedback = FeedbackGuard()
    private var generation = UUID()
    private var lastReading = Date.distantPast
    private let session = AVAudioSession.sharedInstance()
    private var ownsSession = false
    private var savedDuration = 0.0
    private var route = [String]()
    var fresh:Bool { running && lastReading.timeIntervalSinceNow > -0.35 }

    private var routeIDs:[String] {
        let active = session.currentRoute
        return (active.inputs + active.outputs).map(\.uid)
    }

    func checkRoute() {
        guard running else { return }
        if route != routeIDs || engine?.isRunning != true {
            stop()
            error = "Audio route changed. Turn the microphone back on to use the new route."
        }
    }

    func setMonitoring(_ enabled:Bool) {
        guard running, let engine, engine.isRunning, route == routeIDs else {
            checkRoute()
            return
        }
        feedback = FeedbackGuard()
        feedbackMuted = false
        monitoring = enabled
        applyMonitor()
    }

    private func applyMonitor() {
        monitor?.set(level:monitoring ? voiceVolume : 0,reverb:reverb,
                     speaker:speaker,echoCancelled:echoCancelled)
    }

    func start(split requested:Bool = false, hearVoice:Bool = false) async {
        guard !requesting else { return }
        if running { stop() }
        error = ""
        let token = UUID()
        generation = token
        requesting = true
        let permitted = await AVAudioApplication.requestRecordPermission()
        guard token == generation else { return }
        defer { if token == generation { requesting = false } }
        guard permitted else {
            error = "Enable microphone access in Settings to use pitch and level meters."
            return
        }
        do {
            savedDuration = session.preferredIOBufferDuration
            try session.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker])
            ownsSession = true
            try? session.setPreferredIOBufferDuration(0.005)
            if #available(iOS 27, *) {
                _ = try await session.activate(options:[])
                guard token == generation else { return }
            } else { try session.setActive(true) }
            let usb = session.availableInputs?.first { $0.portType == .usbAudio }
            if let usb {
                try session.setPreferredInput(usb)
                if session.maximumInputNumberOfChannels >= 2 { try? session.setPreferredInputNumberOfChannels(2) }
            }
            if session.currentRoute.outputs.first?.portType == .builtInReceiver && usb == nil {
                try session.overrideOutputAudioPort(.speaker)
            }
            let builtIn = session.currentRoute.outputs.first?.portType == .builtInSpeaker &&
                          session.currentRoute.inputs.first?.portType == .builtInMic
            if #available(iOS 18.2, *), builtIn, session.isEchoCancelledInputAvailable {
                try? session.setPrefersEchoCancelledInput(true)
                echoCancelled = session.isEchoCancelledInputEnabled
            }
            let input = AVAudioEngine()
            let node = input.inputNode
            // Prefer Apple's music-capable echo canceller. On older speakers
            // use the voice processor with minimum ducking and automatic gain off.
            if builtIn && !echoCancelled {
                try? node.setVoiceProcessingEnabled(true)
                if node.isVoiceProcessingEnabled {
                    node.isVoiceProcessingAGCEnabled = false
                    node.voiceProcessingOtherAudioDuckingConfiguration =
                        .init(enableAdvancedDucking:false,duckingLevel:.min)
                    echoCancelled = true
                }
            }
            let format = node.outputFormat(forBus:0)
            guard format.sampleRate > 0, format.channelCount > 0,
                  input.outputNode.inputFormat(forBus:0).channelCount > 0
            else { throw ConnectionIssue("No microphone input") }
            stereoUSB = session.currentRoute.inputs.first?.portType == .usbAudio && format.channelCount >= 2
            guard !requested || stereoUSB else { throw ConnectionIssue("Two USB channels required") }
            split = requested && stereoUSB
            monitor = try VocalMonitor(engine:input,source:node,format:format)
            let tap = VoiceAnalyzer().tap(split:format.channelCount >= 2) { [weak self] voices,tone in
                Task { @MainActor [weak self] in
                    guard let self, self.running, self.generation == token else { return }
                    self.lastReading = Date()
                    self.readings = self.split ? voices : Array(voices.prefix(1))
                    if self.monitoring, self.feedback.triggered(tone) {
                        self.setMonitoring(false)
                        self.voiceVolume = min(self.voiceVolume,0.2)
                        self.feedbackMuted = true
                    }
                }
            }
            node.installTap(onBus:0,bufferSize:2048,format:nil,block:tap)
            engine = input
            input.prepare()
            try input.start()
            let output = session.currentRoute.outputs.first
            route = routeIDs
            speaker = output?.portType == .builtInSpeaker
            outputName = output?.portName ?? ""
            bufferMS = Int((session.ioBufferDuration * 1000).rounded())
            running = true
            if hearVoice { setMonitoring(true) }
        } catch {
            guard generation == token else { return }
            stop()
            self.error = "Microphone unavailable. You can still sing along."
        }
    }

    func stop() {
        generation = UUID()
        requesting = false
        monitoring = false
        applyMonitor()
        feedbackMuted = false
        running = false
        engine?.stop()
        engine?.inputNode.removeTap(onBus:0)
        monitor = nil
        engine = nil
        readings = []
        stereoUSB = false
        split = false
        speaker = false
        outputName = ""
        echoCancelled = false
        if ownsSession {
            if #available(iOS 18.2, *) { try? session.setPrefersEchoCancelledInput(false) }
            try? session.setPreferredInput(nil)
            try? session.setCategory(.playback,mode:.default)
            if savedDuration > 0 { try? session.setPreferredIOBufferDuration(savedDuration) }
            ownsSession = false
        }
    }
}
