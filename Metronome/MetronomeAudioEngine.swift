import AVFoundation

/// Low-latency audio scheduler for the metronome click sounds.
///
/// The engine generates short PCM buffers in memory and schedules them on an
/// `AVAudioPlayerNode` slightly ahead of playback time. Scheduling ahead keeps
/// audio timing steady while still allowing tempo, accent, and time signature
/// changes to be read between beats from provider closures.
@MainActor
final class MetronomeAudioEngine {
    /// AVFoundation graph that owns the player node and output path.
    private let engine = AVAudioEngine()

    /// Player node used for sample-accurate buffer scheduling.
    private let player = AVAudioPlayerNode()

    /// Sample rate used for generated click buffers and scheduling math.
    private let sampleRate = 44_100.0

    /// Amount of future audio, in seconds, to keep scheduled.
    private let lookAheadSeconds = 0.12

    /// Timer interval, in seconds, used to top up the scheduled beat queue.
    private let schedulerInterval = 0.025

    /// Short startup delay that gives the player a render time before beat one.
    private let firstBeatDelay = 0.06

    /// Mono output format shared by all generated buffers.
    private let outputFormat: AVAudioFormat

    /// Higher-pitched click used for beat one when accents are enabled.
    private let downbeatBuffer: AVAudioPCMBuffer

    /// Mid-pitched click used for the first beat of each later three-beat
    /// group in compound time signatures when accents are enabled.
    private let groupBeatBuffer: AVAudioPCMBuffer

    /// Standard click used for unaccented beats.
    private let beatBuffer: AVAudioPCMBuffer

    /// Initial silent buffer used to prime the player before scheduling clicks.
    private let silenceBuffer: AVAudioPCMBuffer

    /// Timer that periodically schedules additional beats.
    private var scheduler: Timer?

    /// Absolute player sample time for the next beat to schedule.
    private var nextSampleTime: AVAudioFramePosition?

    /// Zero-based position within the bar of the next beat to schedule.
    private var beatInBar = 0

    /// Time signature of the bar being scheduled. When the provider returns a
    /// different signature, the next beat starts a new bar.
    private var barSignature: TimeSignature?

    /// Tracks whether the AVAudioEngine graph has been attached and connected.
    private var isConfigured = false

    /// Generates the click buffers and prepares the output format.
    init() {
        outputFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        downbeatBuffer = Self.makeClickBuffer(frequency: 1_500, format: outputFormat)
        groupBeatBuffer = Self.makeClickBuffer(frequency: 1_250, format: outputFormat)
        beatBuffer = Self.makeClickBuffer(frequency: 1_000, format: outputFormat)
        silenceBuffer = Self.makeSilenceBuffer(duration: firstBeatDelay, format: outputFormat)
    }

    /// Starts audio playback and schedules the first batch of metronome beats.
    ///
    /// - Parameters:
    ///   - bpmProvider: Closure that returns the current tempo. It is evaluated
    ///     while scheduling each beat, so tempo changes apply during playback.
    ///   - accentProvider: Closure that returns whether accented beats should
    ///     use the higher-pitched click buffers.
    ///   - timeSignatureProvider: Closure that returns the current time
    ///     signature. A change starts a new bar on the next scheduled beat.
    ///   - onBeat: Main-actor callback invoked when each scheduled beat should
    ///     be reflected in the UI. It receives the zero-based beat within the
    ///     bar and the time signature that beat was scheduled in.
    func start(
        bpmProvider: @escaping () -> Int,
        accentProvider: @escaping () -> Bool,
        timeSignatureProvider: @escaping () -> TimeSignature,
        onBeat: @escaping (Int, TimeSignature) -> Void
    ) {
        configureIfNeeded()
        stopScheduler()

        beatInBar = 0
        barSignature = nil
        nextSampleTime = nil

        do {
            if !engine.isRunning {
                try engine.start()
            }
        } catch {
            return
        }

        player.stop()
        player.scheduleBuffer(silenceBuffer, at: nil, options: [])
        player.play()

        let scheduler = Timer(timeInterval: schedulerInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.schedulePendingBeats(
                    bpmProvider: bpmProvider,
                    accentProvider: accentProvider,
                    timeSignatureProvider: timeSignatureProvider,
                    onBeat: onBeat
                )
            }
        }

        scheduler.tolerance = 0.005
        // Common modes keep the clicks going while a menu is open.
        RunLoop.main.add(scheduler, forMode: .common)
        self.scheduler = scheduler
        schedulePendingBeats(
            bpmProvider: bpmProvider,
            accentProvider: accentProvider,
            timeSignatureProvider: timeSignatureProvider,
            onBeat: onBeat
        )
    }

    /// Stops scheduling and playback, then resets scheduler position.
    func stop() {
        stopScheduler()
        nextSampleTime = nil
        beatInBar = 0
        barSignature = nil
        player.stop()
    }

    /// Attaches and connects the player node the first time audio starts.
    private func configureIfNeeded() {
        guard !isConfigured else { return }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        isConfigured = true
    }

    /// Invalidates the scheduling timer.
    private func stopScheduler() {
        scheduler?.invalidate()
        scheduler = nil
    }

    /// Schedules all beats needed to fill the current look-ahead window.
    ///
    /// The player node accepts absolute sample times. This method translates the
    /// current BPM into sample intervals, picks the click buffer for the beat's
    /// position in the bar, and schedules a matching UI pulse for the same
    /// future offset.
    ///
    /// - Parameters:
    ///   - bpmProvider: Supplies the latest tempo value.
    ///   - accentProvider: Supplies the latest accent option.
    ///   - timeSignatureProvider: Supplies the latest time signature.
    ///   - onBeat: Main-actor callback for the visual beat position.
    private func schedulePendingBeats(
        bpmProvider: () -> Int,
        accentProvider: () -> Bool,
        timeSignatureProvider: () -> TimeSignature,
        onBeat: @escaping (Int, TimeSignature) -> Void
    ) {
        guard player.isPlaying,
              let renderTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: renderTime)
        else {
            return
        }

        let currentSample = playerTime.sampleTime
        let lookAheadSamples = AVAudioFramePosition(lookAheadSeconds * sampleRate)

        if nextSampleTime == nil {
            nextSampleTime = currentSample + AVAudioFramePosition(firstBeatDelay * sampleRate)
        }

        while let scheduledSample = nextSampleTime, scheduledSample < currentSample + lookAheadSamples {
            let signature = timeSignatureProvider()
            if signature != barSignature {
                barSignature = signature
                beatInBar = 0
            }

            let beat = beatInBar
            let accent = accentProvider() ? signature.accent(forBeat: beat) : .regular
            let when = AVAudioTime(sampleTime: scheduledSample, atRate: sampleRate)

            player.scheduleBuffer(clickBuffer(for: accent), at: when, options: [])

            let pulseDelay = max(0, Double(scheduledSample - currentSample) / sampleRate)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(pulseDelay * 1_000_000_000))
                onBeat(beat, signature)
            }

            let clampedBPM = min(Design.maxBPM, max(Design.minBPM, bpmProvider()))
            let intervalSamples = AVAudioFramePosition((60.0 / Double(clampedBPM)) * sampleRate)
            nextSampleTime = scheduledSample + intervalSamples
            beatInBar = (beat + 1) % signature.beatsPerBar
        }
    }

    /// Returns the click buffer for a beat's accent level.
    ///
    /// - Parameter accent: Accent level of the beat being scheduled.
    /// - Returns: The downbeat, group, or standard click buffer.
    private func clickBuffer(for accent: BeatAccent) -> AVAudioPCMBuffer {
        switch accent {
        case .downbeat: downbeatBuffer
        case .groupStart: groupBeatBuffer
        case .regular: beatBuffer
        }
    }

    /// Creates a short decaying square-wave click.
    ///
    /// - Parameters:
    ///   - frequency: Frequency, in hertz, for the click tone.
    ///   - format: Audio format for the returned buffer.
    /// - Returns: A PCM buffer containing the generated click.
    private static func makeClickBuffer(frequency: Double, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let duration = 0.06
        let decayEnd = 0.05
        let attackEnd = 0.001
        let frameCount = AVAudioFrameCount(duration * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount

        guard let samples = buffer.floatChannelData?[0] else {
            return buffer
        }

        for frame in 0..<Int(frameCount) {
            let time = Double(frame) / format.sampleRate
            let amplitude: Double

            if time < attackEnd {
                amplitude = 0.25 * (time / attackEnd)
            } else if time <= decayEnd {
                let progress = (time - attackEnd) / (decayEnd - attackEnd)
                amplitude = 0.25 * pow(0.0001 / 0.25, progress)
            } else {
                amplitude = 0
            }

            let phase = sin(2 * Double.pi * frequency * time)
            samples[frame] = Float((phase >= 0 ? 1 : -1) * amplitude)
        }

        return buffer
    }

    /// Creates a silent PCM buffer used to prime the player.
    ///
    /// - Parameters:
    ///   - duration: Length of the buffer in seconds.
    ///   - format: Audio format for the returned buffer.
    /// - Returns: A PCM buffer containing silence.
    private static func makeSilenceBuffer(duration: Double, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let frameCount = AVAudioFrameCount(duration * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        return buffer
    }
}
