import AVFoundation
import UIKit

/// One audio engine for both sides of the conversation: the mic going in and
/// Coach's voice coming out. Sharing it is what lets iOS voice processing
/// cancel Coach's own voice from the mic — so the mic can stay open while
/// Coach talks, and you can simply start talking to cut in.
@MainActor
final class AudioHub {
    static let shared = AudioHub()

    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    /// Short cues (a tick per counted rep, a two-note at target) on their
    /// own node, so they never queue behind Coach's sentences.
    private let cuePlayer = AVAudioPlayerNode()
    /// Coach's voice and cues pass through here on the way out: a gain
    /// (the voice-level slider, plus a lift when the music dip is light)
    /// and a limiter so the lift never clips.
    private let voiceBus = AVAudioMixerNode()
    private let lift = AVAudioUnitEQ(numberOfBands: 0)
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private lazy var tickBuffer = Self.tone([(1046, 0.06)], gain: 0.22)
    private lazy var targetBuffer = Self.tone([(880, 0.08), (1318, 0.12)], gain: 0.26)
    /// The workout's done: a rising arpeggio.
    private lazy var fanfareBuffer = Self.tone([(523, 0.09), (659, 0.09), (784, 0.09), (1046, 0.28)], gain: 0.28)
    /// Coach's audio format: Cloud TTS LINEAR16 at 24 kHz, mono.
    nonisolated static let voiceFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

    private var configured = false
    private var engineStarted = false
    /// The engine wouldn't start with echo cancellation on: leave it off
    /// until the app restarts.
    private var echoCancellationRefused = false
    private var sessionActive = false
    private(set) var echoCancelling = false
    /// Headphones (wired or Bluetooth) are connected. Tracked separately
    /// from the current route: once voice processing has pulled audio onto
    /// the speaker, the route no longer shows the headphones at all.
    private(set) var headphonesConnected = false

    /// Posted when audio had to be rebuilt (a call, Siri, a device
    /// connecting): anyone listening should stop and listen again.
    static let resetNotification = Notification.Name("AudioHubReset")

    private init() {
        // A call, Siri, an alarm: playback stops, and waiting speech must be
        // released or Coach looks like it's talking forever.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                if raw == AVAudioSession.InterruptionType.began.rawValue {
                    Self.log("interruption began")
                    self.player.stop()
                } else {
                    Self.log("interruption ended")
                    NotificationCenter.default.post(name: Self.resetNotification, object: nil)
                }
            }
        }
        // The hardware changed under the engine (AirPods in or out): it has
        // stopped. Release playback; the next start brings it back up, and
        // the mic restarts so its tap matches the new input.
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                Self.log("engine configuration changed")
                self.player.stop()
                NotificationCenter.default.post(name: Self.resetNotification, object: nil)
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            MainActor.assumeIsolated {
                self.routeChanged(raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)), previous: previous)
            }
        }
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?, previous: AVAudioSessionRouteDescription?) {
        let current = AVAudioSession.sharedInstance().currentRoute
        defer {
            Self.log("route change \(reason.map { String($0.rawValue) } ?? "?") from [\(previous.map(Self.describe) ?? "-")] to [\(Self.describe(current))] headphones=\(headphonesConnected) engine=\(engine.isRunning) session=\(sessionActive) other=\(AVAudioSession.sharedInstance().isOtherAudioPlaying)")
        }
        let before = headphonesConnected
        switch reason {
        case .oldDeviceUnavailable:
            if let previous, Self.headphones(in: previous) { headphonesConnected = Self.headphones(in: current) }
        default:
            if Self.headphones(in: current) { headphonesConnected = true }
        }
        // Headphones came or went: echo cancellation needs retuning, which
        // happens when the mic restarts.
        if before != headphonesConnected, sessionActive {
            NotificationCenter.default.post(name: Self.resetNotification, object: nil)
        }
    }

    /// Where audio is going right now, for the mic button's long-press —
    /// so a tester can say exactly what happened.
    var routeLines: [String] {
        let route = AVAudioSession.sharedInstance().currentRoute
        let out = route.outputs.map(\.portName).joined(separator: ", ")
        let input = route.inputs.map(\.portName).joined(separator: ", ")
        return [
            "Sound out: \(out.isEmpty ? "none" : out)",
            "Mic: \(input.isEmpty ? "none" : input)",
            "Headphones: \(headphonesConnected ? "yes" : "no") · Echo cancel: \(echoCancelling ? "on" : "off")",
        ]
    }

    /// Session + graph, once; then makes sure the engine is running.
    /// `reconfigure`: the mic isn't tapped right now, so echo cancellation
    /// may be switched on or off to suit the current route.
    func start(reconfigure: Bool = false) throws {
        let session = AVAudioSession.sharedInstance()
        // Already up exactly as wanted: nothing to do. Coach calls this
        // before every line, and each full pass re-activated the session
        // on the main thread (and logged), three times per reply.
        if !reconfigure, sessionActive, engineStarted, engine.isRunning, !needsCategory(session) { return }
        let began = Date()
        defer {
            let ms = Int(Date().timeIntervalSince(began) * 1000)
            if ms >= 30 { Self.log("start took \(ms) ms") }
        }
        // Before we take the session, the route is the system's own — if
        // headphones are on, it shows them.
        if !sessionActive {
            headphonesConnected = Self.headphones(in: session.currentRoute)
            Self.log("start: system route [\(Self.describe(session.currentRoute))] headphones=\(headphonesConnected) otherAudio=\(session.isOtherAudioPlaying)")
        }
        // Only when it's actually different. iOS reports .duckOthers with
        // .mixWithOthers added, so an equality test was always false and
        // re-set the category every time Coach spoke: the route flipped to
        // the earpiece and back mid-set, and words were lost in the flips.
        if needsCategory(session) {
            try session.setCategory(.playAndRecord, mode: .default, options: Self.categoryOptions)
            Self.log("category set: options=\(session.categoryOptions.rawValue)")
        }
        if !sessionActive { Self.keepMusicSmooth(session) }
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        sessionActive = true
        if Self.headphones(in: session.currentRoute) { headphonesConnected = true }

        if !configured {
            for node in [player, cuePlayer, voiceBus, lift, limiter] as [AVAudioNode] { engine.attach(node) }
            engine.connect(player, to: voiceBus, format: Self.voiceFormat)
            engine.connect(cuePlayer, to: voiceBus, format: Self.voiceFormat)
            engine.connect(voiceBus, to: lift, format: Self.voiceFormat)
            engine.connect(lift, to: limiter, format: Self.voiceFormat)
            engine.connect(limiter, to: engine.mainMixerNode, format: Self.voiceFormat)
            configured = true
        }
        applyLevels()

        // Echo cancellation only where it's needed and safe: Coach on the
        // phone's own speaker, nothing else playing. Voice processing can't
        // run with Bluetooth headphones — iOS pulls the audio off them onto
        // the speaker — and with headphones the mic can't hear Coach
        // anyway. With music playing it fights the other app's audio.
        // Captions mode: Coach doesn't talk, so there's nothing to cancel —
        // and voice processing would dip your music.
        let wanted = wantsEchoCancellation(session)
        if (reconfigure || !engineStarted), wanted != engine.inputNode.isVoiceProcessingEnabled, !player.isPlaying {
            if engine.isRunning { engine.stop() }
            do {
                try engine.inputNode.setVoiceProcessingEnabled(wanted)
                if wanted, #available(iOS 17.0, *) {
                    // Other audio dips only while someone's actually talking.
                    engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                        .init(enableAdvancedDucking: true, duckingLevel: CoachMix.dip == .full ? .mid : .min)
                }
            } catch {
                // The simulator and some routes refuse it; the app still
                // works, you just can't talk over Coach on the speaker.
            }
        }
        echoCancelling = engine.inputNode.isVoiceProcessingEnabled
        Self.log("start(reconfigure: \(reconfigure)): route [\(Self.describe(session.currentRoute))] headphones=\(headphonesConnected) wantedEcho=\(wanted) echo=\(echoCancelling)")
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
            engineStarted = true
        }
    }

    /// Your music lagged and glitched while the mic was open, even with
    /// Coach silent. The audio hardware is shared: whatever sample rate and
    /// buffer size we ask for, Spotify has to run at too. Unasked, a
    /// play-and-record session drops to a tiny buffer (and may switch the
    /// sample rate), which starves other apps' playback. So: keep the rate
    /// the hardware is already at, and ask for a music-sized buffer. The
    /// mic doesn't need low latency; it only counts reps and hears speech.
    private static func keepMusicSmooth(_ session: AVAudioSession) {
        let rate = session.sampleRate
        if rate > 0 { try? session.setPreferredSampleRate(rate) }
        try? session.setPreferredIOBufferDuration(0.023)
        log("music-smooth: rate \(Int(rate)) Hz, buffer asked 23 ms (was \(Int(session.ioBufferDuration * 1000)) ms)")
    }

    private func wantsEchoCancellation(_ session: AVAudioSession) -> Bool {
        !echoCancellationRefused && CoachMix.voiceOn && !headphonesConnected && !session.isOtherAudioPlaying
    }

    /// The session isn't set up the way the mix wants it. Compared on
    /// .duckOthers itself: iOS adds .mixWithOthers whenever we ask for
    /// ducking, so a plain equality test was always false.
    private func needsCategory(_ session: AVAudioSession) -> Bool {
        let wanted = Self.categoryOptions
        return session.category != .playAndRecord
            || session.categoryOptions.contains(.duckOthers) != wanted.contains(.duckOthers)
            || !session.categoryOptions.isSuperset(of: wanted)
    }

    /// Coach's level, as set now. Cheap; safe any time.
    private func applyLevels() {
        lift.globalGain = CoachMix.voiceGainDB()
    }

    /// The voice, level or dip setting changed. Levels apply at once. If
    /// the music's dip has to change (or echo cancellation, which dips it
    /// too), the session is let go and taken back — iOS only brings other
    /// audio back up when an app releases its session — and the mic is
    /// reopened on the new setup. `retake: false` (live voice owns the mic
    /// and can't reopen it) leaves the dip for the next session.
    func applyMix(retake: Bool = true) {
        applyLevels()
        guard retake else { return }
        let session = AVAudioSession.sharedInstance()
        let echoWrong = engineStarted && engine.inputNode.isVoiceProcessingEnabled != wantsEchoCancellation(session)
        guard sessionActive, needsCategory(session) || echoWrong else { return }
        Self.log("mix changed: voice=\(CoachMix.voiceOn) dip=\(CoachMix.dip.rawValue) — retaking the session")
        player.stop()
        cuePlayer.stop()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        sessionActive = false
        do { try start(reconfigure: true) } catch { Self.log("mix: restart failed \(error.localizedDescription)") }
        NotificationCenter.default.post(name: Self.resetNotification, object: nil)
    }

    /// You can talk over Coach without the mic hearing Coach: its voice is
    /// cancelled from the mic, or it's in your ears.
    var canTalkOver: Bool {
        echoCancelling || headphonesConnected
    }

    /// The on-phone voice log, if anything has been written to it.
    /// The log holds what the mic heard: it goes when the person does
    /// (sign out, start over, delete account).
    static func deleteLog() {
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("audio-log.txt") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static var logFileURL: URL? {
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("audio-log.txt"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Audio decisions, for testing on a phone over the Xcode console.
    /// On in every build (TestFlight included — that's where the real
    /// evidence is), local only, capped at ~512 KB by dropping the oldest
    /// half when it grows past that. Transcripts are in here, so it never
    /// leaves the phone unless you hand it over.
    static func log(_ message: String) {
        let line = "\(Date().formatted(date: .abbreviated, time: .standard)) [audio] \(message)"
        #if DEBUG
        print(line)
        #endif
        // Also to a file in the app's Documents, so it can be pulled off a
        // phone after a test even when the console connection drops.
        if let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("audio-log.txt"),
           let data = (line + "\n").data(using: .utf8) {
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
               size > 512_000, let whole = try? Data(contentsOf: url) {
                try? whole.suffix(256_000).write(to: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    private static func describe(_ route: AVAudioSessionRouteDescription) -> String {
        "out: " + route.outputs.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", ")
            + " / in: " + route.inputs.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", ")
    }

    private static func headphones(in route: AVAudioSessionRouteDescription) -> Bool {
        let ports: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE,
                                               .usbAudio, .carAudio, .airPlay]
        return route.outputs.contains { ports.contains($0.portType) }
    }

    /// Plays alongside your music rather than stopping it, with the music
    /// lowered while the conversation is on. Bluetooth stays in its
    /// full-quality music mode (A2DP) — the hands-free mode turned Spotify
    /// into phone-call audio — so the phone's own mic listens.
    ///
    /// The music is lowered for the whole conversation, not only while
    /// Coach speaks: iOS brings other audio back up only when an app
    /// releases its session, and that closes the mic. Raising it after
    /// every sentence meant a deaf mic after every sentence.
    ///
    /// Only the Full dip asks iOS to duck. Off, Light and captions mode
    /// mix with your music and never lower or pause it.
    private static var categoryOptions: AVAudioSession.CategoryOptions {
        CoachMix.voiceOn && CoachMix.dip == .full
            ? [.defaultToSpeaker, .duckOthers, .allowBluetoothA2DP]
            : [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP]
    }

    /// Plays one buffer of Coach's voice; returns when it has been heard (or
    /// playback was stopped).
    func play(_ buffer: AVAudioPCMBuffer) async {
        // The engine went down (route change, interruption): bring it back,
        // or skip this chunk rather than play into a stopped engine.
        if !engine.isRunning {
            do { try start() } catch { return }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                done.resume()
            }
            if !player.isPlaying { player.play() }
        }
    }

    func stopPlayback() {
        player.stop()
    }

    enum Cue { case tick, target, fanfare }

    /// A rep was heard (tick) or the set reached its target (two notes).
    /// Plays over Coach's voice and your music; silent if the engine is
    /// down, which only happens outside a conversation. In captions mode
    /// it buzzes instead: nothing over your music.
    func play(cue: Cue) {
        guard CoachMix.voiceOn else {
            switch cue {
            case .tick: UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .target, .fanfare: UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            return
        }
        let chosen: AVAudioPCMBuffer?
        switch cue {
        case .tick: chosen = tickBuffer
        case .target: chosen = targetBuffer
        case .fanfare: chosen = fanfareBuffer
        }
        guard engine.isRunning, let buffer = chosen else { return }
        cuePlayer.scheduleBuffer(buffer, at: nil, options: .interrupts)
        if !cuePlayer.isPlaying { cuePlayer.play() }
    }

    /// A soft inhale: breathy noise, band-limited to where breath lives
    /// (~400–2,500 Hz), swelling in and falling away over about a third of
    /// a second. Quiet — felt more than heard — and a little different each
    /// time, so it never sounds like a sample on loop.
    static func breath(seconds: Double = .random(in: 0.28...0.42), gain: Float = .random(in: 0.035...0.055)) -> AVAudioPCMBuffer? {
        let rate = voiceFormat.sampleRate
        let n = Int(seconds * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: AVAudioFrameCount(n)),
              let out = buffer.floatChannelData?[0] else { return nil }
        // One-pole low-pass at ~2.5 kHz minus one at ~400 Hz: a band-pass.
        let hi = Float(1 - exp(-2 * .pi * 2_500 / rate)), lo = Float(1 - exp(-2 * .pi * 400 / rate))
        var a: Float = 0, b: Float = 0
        let peak = Double.random(in: 0.55...0.7)
        for k in 0..<n {
            let x = Float.random(in: -1...1)
            a += hi * (x - a)
            b += lo * (x - b)
            let p = Double(k) / Double(n)
            // Rises slowly (an inhale), then drops off as the words start.
            let env = p < peak ? sin(.pi / 2 * p / peak) : cos(.pi / 2 * (p - peak) / (1 - peak))
            out[k] = (a - b) * Float(env * env) * gain * 4
        }
        buffer.frameLength = AVAudioFrameCount(n)
        return buffer
    }

    /// Sine notes in a row, each with a quick attack and an exponential
    /// tail, in Coach's own format so they share the mixer.
    private static func tone(_ notes: [(hz: Double, seconds: Double)], gain: Float) -> AVAudioPCMBuffer? {
        let rate = voiceFormat.sampleRate
        let frames = notes.reduce(0) { $0 + Int($1.seconds * rate) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: AVAudioFrameCount(frames)),
              let out = buffer.floatChannelData?[0] else { return nil }
        var i = 0
        for note in notes {
            let n = Int(note.seconds * rate)
            for k in 0..<n {
                let t = Double(k) / rate
                let attack = min(1, t / 0.004)
                let decay = exp(-t * 28)
                out[i] = Float(sin(2 * .pi * note.hz * t) * attack * decay) * gain
                i += 1
            }
        }
        buffer.frameLength = AVAudioFrameCount(i)
        return buffer
    }

    /// The mic wouldn't open twice running (avfaudio -50: echo cancellation
    /// and the mic's format disagreeing after live voice or a route
    /// change). Rebuild the engine without echo cancellation, which always
    /// starts; you just can't talk over Coach on the speaker.
    func recover() {
        Self.log("recover: rebuilding audio without echo cancellation")
        player.stop()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        echoCancellationRefused = true
        echoCancelling = false
        engine.reset()
        NotificationCenter.default.post(name: Self.resetNotification, object: nil)
    }

    /// Lets the mic indicator go out when the conversation is over, and
    /// tells other apps we're done — anything we interrupted can resume.
    func stop() {
        player.stop()
        if engine.isRunning { engine.stop() }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        sessionActive = false
        Self.log("stop: session released")
    }

    /// Decodes Cloud TTS WAV bytes into a buffer the player can schedule.
    /// Off the main thread is fine (and better: it writes and reads a file).
    nonisolated static func buffer(fromWAV data: Data) throws -> AVAudioPCMBuffer {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("coach-\(UUID().uuidString).wav")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: buffer)
        guard file.processingFormat.sampleRate == voiceFormat.sampleRate,
              file.processingFormat.channelCount == voiceFormat.channelCount else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        return buffer
    }
}
