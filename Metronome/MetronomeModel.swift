import Combine
import Foundation

/// Main-actor state model for the metronome UI and audio engine.
///
/// `MetronomeModel` is the single source of truth for user-editable tempo,
/// time signature, play/stop state, the current beat position, and the accent
/// option. The SwiftUI view observes this object, while the audio engine reads
/// values through provider closures so tempo, time signature, and accent changes
/// take effect while playback is running.
@MainActor
final class MetronomeModel: ObservableObject {
    /// Current tempo in beats per minute.
    ///
    /// Assignments are clamped to `Design.minBPM...Design.maxBPM`. Use
    /// `setBPM(_:)`, `incrementBPM()`, or `decrementBPM()` when changing tempo
    /// from UI controls so all callers share the same range behavior.
    @Published var bpm: Int = 120 {
        didSet {
            let clamped = Self.clamp(bpm)
            if bpm != clamped {
                bpm = clamped
            }
        }
    }

    /// Indicates whether the metronome is actively scheduling audio clicks.
    @Published private(set) var isRunning = false

    /// Time signature that groups clicks into bars.
    ///
    /// Each click is one beat of the signature, so x/8 signatures click on
    /// every eighth note. Changing it while running starts a new bar on the
    /// next click.
    @Published var timeSignature: TimeSignature = .fourFour {
        didSet {
            if timeSignature != oldValue {
                currentBeat = nil
            }
        }
    }

    /// Zero-based position of the latest click within the bar, or `nil` while
    /// stopped and until the first click in the current time signature.
    ///
    /// `ContentView` lights the matching dot in the LCD beat row.
    @Published private(set) var currentBeat: Int?

    /// Controls whether accented beats use higher-pitched clicks: beat one of
    /// every bar, plus the start of each three-beat group in 6/8, 9/8, and 12/8.
    @Published var accentFirstBeat = true

    /// Audio scheduler responsible for generating and playing click buffers.
    private let audioEngine = MetronomeAudioEngine()

    /// Raises the tempo by one BPM, respecting the configured maximum.
    func incrementBPM() {
        bpm = Self.clamp(bpm + 1)
    }

    /// Lowers the tempo by one BPM, respecting the configured minimum.
    func decrementBPM() {
        bpm = Self.clamp(bpm - 1)
    }

    /// Sets the tempo to an explicit value after clamping it into range.
    ///
    /// - Parameter value: Requested tempo in beats per minute.
    func setBPM(_ value: Int) {
        bpm = Self.clamp(value)
    }

    /// Starts playback when stopped, or stops playback when running.
    func toggleRunning() {
        isRunning ? stop() : start()
    }

    /// Starts the metronome and begins scheduling clicks.
    ///
    /// The engine receives closures instead of fixed values so BPM, time
    /// signature, and accent changes are picked up between scheduled beats
    /// without restarting audio.
    func start() {
        guard !isRunning else { return }

        isRunning = true
        currentBeat = nil

        audioEngine.start(
            bpmProvider: { [weak self] in self?.bpm ?? 120 },
            accentProvider: { [weak self] in self?.accentFirstBeat ?? true },
            timeSignatureProvider: { [weak self] in self?.timeSignature ?? .fourFour },
            onBeat: { [weak self] beat, signature in self?.showBeat(beat, in: signature) }
        )
    }

    /// Stops playback and clears the lit beat dot.
    func stop() {
        guard isRunning else { return }

        isRunning = false
        audioEngine.stop()
        currentBeat = nil
    }

    /// Moves the lit LCD dot to the beat that is sounding now.
    ///
    /// Beats scheduled before a time signature change are ignored, so the dot
    /// never lands on a position from the previous signature.
    ///
    /// - Parameters:
    ///   - beat: Zero-based beat position within the bar.
    ///   - signature: Time signature the beat was scheduled in.
    private func showBeat(_ beat: Int, in signature: TimeSignature) {
        guard isRunning, signature == timeSignature else { return }

        currentBeat = beat
    }

    /// Clamps a tempo to the supported BPM range.
    ///
    /// - Parameter value: Requested tempo in beats per minute.
    /// - Returns: `value` limited to `Design.minBPM...Design.maxBPM`.
    private static func clamp(_ value: Int) -> Int {
        min(Design.maxBPM, max(Design.minBPM, value))
    }
}
