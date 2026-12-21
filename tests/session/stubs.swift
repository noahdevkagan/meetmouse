import Foundation

// Headless stand-ins for the heavy leaves LiveSessionViewModel touches.
// Everything else in the harness is the app's REAL code (symlinked in
// run.sh) — these stubs exist only because the real types need FluidAudio,
// Yams, or live audio hardware. Keep each surface to exactly what the
// view model calls; a compile error here means the VM grew a dependency
// and the stub should grow with it.

/// Which audio source a diarization result describes (real one lives in
/// AudioCaptureManager).
enum DiarizationChannel: String, Sendable {
    case mic
    case system
}

/// Capture stub: exposes the same callback surface, records lifecycle
/// calls, never touches audio hardware. Tests drive the VM through these
/// hooks — the same path live capture uses.
@MainActor
final class AudioCaptureManager {
    /// The most recently constructed instance — startLive() news one up
    /// internally, so tests reach the wired instance through here.
    static var last: AudioCaptureManager?

    var contextualHints: [String] = []
    var expectedParticipants: [String] = []
    var vocabulary: VocabularyNormalizer?
    var isMicOnly = false
    var remoteSpeechPending = false
    var isAppleCall = false
    private(set) var stopped = false
    /// Mirrors the real manager's engine attribution (recorded into saved
    /// sessions); tests can override to assert the header line.
    var engineLabel = "stub"
    var transcriptionEngine: TranscriptionEngine = .parakeetV2
    private(set) var language: ResolvedMeetingLanguage
    private(set) var startTime = Date()

    var onUtterance: ((Utterance) -> Void)?
    var onPartialText: ((String, String) -> Void)?
    var onSpeakerSegments: ((DiarizationChannel, [SpeakerSegment]) -> Void)?
    var onStatus: ((String) -> Void)?
    var onSystemAudioLost: (() -> Void)?
    var onSystemAudioRestored: (() -> Void)?
    var onMicWarning: ((MicWarning?) -> Void)?
    var onOutputRoute: ((Bool) -> Void)?
    /// Recorded renames (label, name) — the real manager routes these to
    /// the channel diarizers and the voice-profile store.
    private(set) var renames: [(String, String)] = []

    init(language: ResolvedMeetingLanguage) {
        self.language = language
        Self.last = self
    }
    func start() async throws { startTime = Date() }
    func stop() { stopped = true }
    /// The real speaker-bleed gate, driven the way the real manager drives
    /// it: Stop closes it (drain) and releases hand lines over synchronously.
    let shortEchoGate = ShortEchoGate()
    func drainHeldShortLines() -> [Utterance] { shortEchoGate.close() }
    /// Lines the recognizers had not handed over at Stop, and what their
    /// last pass returns after it.
    var undelivered: [Utterance] = []
    func drainUndelivered() -> [Utterance] { defer { undelivered = [] }; return undelivered }
    var finalWords: [Utterance] = []
    var finalWordsDelay: Duration?
    func finishTranscription() async -> [Utterance] {
        if let finalWordsDelay { try? await Task.sleep(for: finalWordsDelay) }
        return finalWords
    }
    /// The real manager's main-thread release block.
    func releaseHeldShortLines(now: TimeInterval) {
        for u in shortEchoGate.release(now: now) { onUtterance?(u) }
    }

    enum LanguageSwitchPhase: Sendable { case downloading, loading }
    /// Phases a switch reports before finishing, and an optional failure.
    var switchPhases: [LanguageSwitchPhase] = []
    var switchError: Error?
    private(set) var languageSwitches: [String] = []
    @discardableResult
    func switchLanguage(to target: ResolvedMeetingLanguage,
                        onPhase: @escaping @Sendable @MainActor (LanguageSwitchPhase) -> Void)
        async throws -> TranscriptionEngine {
        for phase in switchPhases { onPhase(phase) }
        if let switchError { throw switchError }
        language = target
        transcriptionEngine = target.preferredEngine
        languageSwitches.append(target.code)
        return target.preferredEngine
    }
    func renameSpeaker(_ label: String, to name: String) { renames.append((label, name)) }
    /// What the whole-call speaker pass returns after Stop (the real one
    /// runs FluidAudio's offline pipeline in each channel's diarizer), and
    /// how long it takes.
    var finalPass: [(channel: DiarizationChannel, segments: [SpeakerSegment])] = []
    var finalPassDelay: Duration?
    private(set) var finalPassCancelled = false
    func cancelFinalSpeakerPass() { finalPassCancelled = true }
    func finalSpeakerPass() async -> [(channel: DiarizationChannel, segments: [SpeakerSegment])] {
        if let finalPassDelay { try? await Task.sleep(for: finalPassDelay) }
        return finalPass
    }
}

/// Minimal rubric: stock tuning, no custom signals.
struct Rubric {
    var builtins: RubricTuning = [:]
    var customSemanticSignals: [CustomSemanticSignal] = []
    static let builtInDefault = Rubric()
}

@MainActor
final class SettingsViewModel {
    var usesCloudAI = false
    var selectedModel = "stub-model"
    var effectiveModel: String { selectedModel }
    var semanticCoachEnabled = false
    var useMock = true
    var defaultMeetingMinutes = 0
    var hasCheckedModels = false
    var ollamaReachable = false
    var availableModels: [OllamaModel] = []
    var meetingLanguage: MeetingLanguageSelection = .english
    var notesLanguage: NotesLanguagePreference = .meeting
    func loadRubricOrDefault() throws -> Rubric { Rubric() }
    func prepareAI(ollamaManager: OllamaManager) async -> Bool {
        if usesCloudAI { return true }
        guard await ollamaManager.ensureRunning() else { return false }
        await refreshModels()
        return !availableModels.isEmpty
    }

    // Test hooks. The real path reads this machine's free memory and talks to
    // an engine; these let a test choose the outcome and then assert what the
    // view model DID about it.
    /// Ordered record of the lifecycle's steps, so tests can assert sequence
    /// (refresh before resolve, preload before any pin) rather than only the
    /// final stored value.
    private(set) var callLog: [String] = []
    /// Blocks inside refreshModels until released — lets a test land Stop
    /// exactly during the refresh await.
    var refreshGate: (stream: AsyncStream<Void>, cont: AsyncStream<Void>.Continuation)?

    func refreshModels() async {
        callLog.append("refresh")
        if let gate = refreshGate {
            var it = gate.stream.makeAsyncIterator()
            _ = await it.next()
        }
    }
}

@MainActor
final class OllamaManager {
    enum Status: Equatable { case stopped, running, error(String) }
    var status: Status = .stopped
    /// false simulates an engine that won't come up — one of the ways
    /// activation must settle deterministic.
    var engineAvailable = true
    func start() { status = .running }
    func ensureRunning() async -> Bool { engineAvailable }
}
