import Foundation
import SwiftUI

/// Manages a live coaching session: audio capture → transcription → deterministic signals → nudges.
@MainActor @Observable
final class LiveSessionViewModel {
    var isLive = false
    var utterances: [Utterance] = [] {
        didSet { utteranceGeneration &+= 1 }
    }
    /// Bumped on every utterances write; with the segment list it keys the
    /// diarization relabel cache (applyDiarization).
    @ObservationIgnored private var utteranceGeneration = 0
    @ObservationIgnored private var lastRelabelKey: [DiarizationChannel: ([SpeakerSegment], Int)] = [:]
    /// Coalesced speaker turns (built incrementally by the signal engine) —
    /// the UI renders these instead of re-joining fragments every frame.
    var turns: [Turn] = []

    /// In-flight recognizer text per speaker, rendered as a live pending
    /// line under the committed transcript. Cleared on emit/stop.
    var livePartials: [String: String] = [:]
    @ObservationIgnored private var lastRemotePartial = Date.distantPast
    /// When each pending line first appeared, session-relative.
    @ObservationIgnored private var partialSince: [String: TimeInterval] = [:]
    /// Pending lines saved at Stop, by row, with the channel they came
    /// from. The recognizers' last pass replaces them (applyFinalWords).
    @ObservationIgnored private var provisionalRows: [UUID: String] = [:]
    @ObservationIgnored private var finalWordsTask: Task<Void, Never>?
    @ObservationIgnored private(set) var finalWordsPending = false
    /// When the current stretch of "remote speech pending" began. Steady
    /// room tone or music can hold the far-side window open, so deferral
    /// is capped instead of silencing turn-sensitive nudges all call.
    @ObservationIgnored private var remotePendingSince: Date?

    /// Recognition activity for the compact overlay, not an audio-level meter.
    /// Expired by the view so silence cannot leave a speaker lit indefinitely.
    private(set) var overlaySpeaker: String?
    private(set) var overlaySpeechAt: Date = .distantPast

    /// Capture couldn't get system audio this session (Screen Recording
    /// declined) — the transcript can't tell You from the meeting.
    var micOnly = false
    @ObservationIgnored private var transcriptCleanedAtStop = false

    /// Mic-only because an Apple call (FaceTime/iPhone relay) was active —
    /// deliberate, not a permissions problem. The banner must explain the
    /// call-audio limitation instead of sending users to Screen Recording.
    var appleCallCapture = false

    /// MeetMouse can't hear the user's microphone (access off, or the input
    /// device delivers only silence) — the user's side isn't transcribed.
    /// nil while dismissed (see dismissMicWarning).
    private(set) var micWarning: MicWarning?
    /// A hardware-muted mic reads as silent too, so the user may dismiss the
    /// warning; it stays hidden until the mic is heard again or the cause
    /// changes (e.g. access is then denied).
    private var dismissedMicWarningCause: MicWarning.Cause?

    /// The call plays through the Mac's built-in speakers, so the mic hears
    /// the far side and You/Them labels blur. See OutputRoute.
    private(set) var speakerBleed = SpeakerBleedNotice()
    /// One-line "use headphones" notice: built-in speakers, both channels
    /// captured, not dismissed this session.
    var showsHeadphonesNotice: Bool { speakerBleed.isVisible(micOnly: micOnly) }

    /// This session transcribed on the SFSpeech fallback (high-accuracy
    /// Parakeet model not ready — usually still downloading on a fresh
    /// install). Fragmented "random words" transcripts are expected on
    /// this engine; the UI must say so or users blame settings.
    var usedFallbackEngine = false
    /// A mid-call language switch moved this fallback session onto Parakeet:
    /// the live "reduced accuracy" banner no longer applies. The post-session
    /// note still does — part of the transcript came from the fallback.
    private(set) var leftFallbackEngine = false

    /// Language policy resolved at start and retained through save/review.
    /// It survives Settings changes made during the meeting; only an explicit
    /// switch from the live header (switchLanguage) replaces it.
    private(set) var sessionLanguage: ResolvedMeetingLanguage?

    /// Progress of a mid-call model swap, for the live header banner. Nil for
    /// instant switches (same model, different language).
    enum LanguageSwitchState: Equatable {
        case downloading(String)
        case loading(String)
    }
    private(set) var languageSwitch: LanguageSwitchState?
    private(set) var isSwitchingLanguage = false

    /// Words heard per language (on-device text detection over committed
    /// lines) — names what Auto is hearing, decides whether to tag lines,
    /// and picks the notes language for multi-language meetings.
    private(set) var languageTally = TranscriptLanguageDetector.Tally()

    /// The meeting changed language mid-call. Saved as "auto" so notes
    /// regeneration re-detects instead of trusting the last selection.
    private var sessionLanguageSwitched = false

    /// Wall-clock moment the session started — exports stamp utterances
    /// with real times of day, like other tools' transcripts.
    private(set) var sessionStartDate: Date?
    var nudges: [Nudge] = []
    var activeNudge: Nudge?
    /// Live word-share meter data (you vs. them), updated with each
    /// signal evaluation. Empty in mic-only mode.
    var talkStats = TalkStats()
    var error: String?
    var status: String = ""
    var elapsedTime: TimeInterval = 0
    var preCallContext = PreCallContext()

    /// Supplies the live meeting's real name at save time (wired to the
    /// detection service's window-title capture by the App; nil-returning
    /// when nothing nameable was seen).
    @ObservationIgnored var meetingTitleProvider: (() -> String?)?

    /// End-of-meeting review (structured — both the deterministic and the
    /// LLM path produce the same MeetingReview shape).
    var meetingReview: MeetingReview?
    var isGeneratingSummary = false
    private(set) var reviewAIError: String?

    /// Indices into preCallContext.plannedQuestions that have been covered —
    /// auto-detected (keyword overlap against the user's turns, re-derived
    /// each tick) or ticked by hand in the live checklist.
    var askedPlannedQuestions: Set<Int> = []
    /// Indices the user unchecked by hand. Auto-coverage only ever adds, so
    /// without this pin a false-positive match would re-tick on the next turn.
    private var manuallyUncheckedQuestions: Set<Int> = []
    /// What the planned-question pass has already read: the question list
    /// it was built for, each question's keywords, and the text size of
    /// every "You" turn at the time it was checked (a turn that grew is
    /// read again).
    private struct QuestionScan {
        var questions: [String] = []
        var keywords: [[String]] = []
        var checkedSize: [UUID: Int] = [:]
    }
    private var questionScan = QuestionScan()
    var savedPath: String?
    var showPostSession = false

    /// Pre-call form
    var showPreCallForm = false
    /// The user saved goal / guests / questions for the next call from the
    /// sidebar's "Add goal / questions". The plain Start button then treats
    /// those guests as confirmed for that call; cleared when the call ends.
    var nextCallPrepared = false
    /// Opens the prep form from Start meeting's right-click menu.
    var showPrepForm = false

    /// Questions pasted under the old Advanced → Questions to Ask box become
    /// this call's prepared questions, so they're visible beside Start
    /// instead of joining the next meeting unseen.
    func adoptStandingQuestions(defaults: UserDefaults = .standard) {
        guard !isLive else { return }
        let standing = (defaults.string(forKey: "plannedQuestionsText") ?? "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        defaults.removeObject(forKey: "plannedQuestionsText")
        guard !standing.isEmpty else { return }
        for q in standing where !preCallContext.plannedQuestions.contains(q) {
            preCallContext.plannedQuestions.append(q)
        }
        nextCallPrepared = true
    }

    /// Forget the prepared next call (goal, guests, questions).
    func clearNextCallPrep() {
        preCallContext.meetingGoal = ""
        preCallContext.participants = []
        preCallContext.plannedQuestions = []
        nextCallPrepared = false
    }

    /// Demo replay: the bundled sample meeting playing through the real
    /// pipeline. Demo sessions are never saved and never train adaptation.
    private(set) var isDemo = false
    private var demoTask: Task<Void, Never>?

    /// Silence detection — nudge user to stop if meeting seems over
    var showSilenceWarning = false
    /// The silence looks like a capture failure (nothing was ever really
    /// heard), not a finished meeting — drives the warning card's copy.
    var silenceLooksLikeCaptureGap = false
    private var silenceCheckTask: Task<Void, Never>?
    private let silenceThreshold: TimeInterval = 180  // 3 minutes

    private var captureManager: AudioCaptureManager?
    private var captureStartTask: Task<Void, Never>?
    private var signalTickTask: Task<Void, Never>?
    @ObservationIgnored static var recoveryDirectory = SessionCheckpoint.directory
    @ObservationIgnored private var checkpoint: SessionCheckpoint?
    @ObservationIgnored private var lastCheckpointAt = -Double.infinity
    private var timerTask: Task<Void, Never>?
    private var signalEngine: SignalEngine?
    private var dismissTask: Task<Void, Never>?
    /// Overlay fatigue guard — consecutive ignored nudges quiet the overlay
    /// for the rest of the session until the user interacts again.
    private var backoff = NudgeBackoff()

    // Tier-2 semantic coaching (local LLM heartbeat)
    private var semanticCoach: SemanticCoach?
    private var semanticTask: Task<Void, Never>?

    // Speaker identity
    /// LLM-inferred name suggestions awaiting a one-tap confirm ("Them 1
    /// sounds like Sarah"). Confirming routes through renameSpeaker.
    var speakerNameSuggestions: [SpeakerNameSuggestion] = []
    private var rejectedNameSuggestions: Set<String> = []
    private var nameInference: SpeakerNameInference?
    let visualSpeakerCapture: VisualSpeakerCapture

    init(visualSpeakerCapture: VisualSpeakerCapture? = nil) {
        self.visualSpeakerCapture = visualSpeakerCapture ?? VisualSpeakerCapture()
    }
    /// Every label each diarization channel has published (plus renames) —
    /// relabeled utterances must stay eligible for refined segments.
    private var channelLabels: [DiarizationChannel: Set<String>] = [:]
    /// Renames of undiarized base labels. Remote renames are provisional
    /// display aliases only in a confirmed one-on-one.
    private var baseLabelRenames: [String: String] = [:]
    /// Every rename ever applied ("Them 2" → "Owen"). Incoming segments
    /// are remapped through this: a publish already in flight when the user
    /// renamed still carries the old label and would revert the transcript.
    private var segmentRenames: [String: String] = [:]
    /// Names given to single rows the diarizer had not matched to a voice
    /// (bare "Them"/"Meeting"). The name stays on that row; when a later
    /// pass attributes the row to an unnamed voice, that voice takes it.
    private var unboundNames: [String: DiarizationChannel] = [:]
    /// Utterances the user labeled one row at a time. Their label is the
    /// user's answer, so diarization passes never relabel or split them.
    private var userLabeledRows: Set<UUID> = []
    /// The capture manager of the just-ended session — kept so renaming a
    /// speaker from the post-session view can still save their voice clip.
    private var endedCaptureManager: AudioCaptureManager?
    /// Speaker-snapshot sightings of the meeting that just ended.
    private var endedVisualObservations: [VisualSpeakerObservation] = []
    /// One-on-one alias: the sole remote participant's name, applied to
    /// "Them"-family labels at DISPLAY time only (see displaySpeaker) —
    /// stored utterance labels stay raw, so a second remote voice showing
    /// up just drops the alias and the numbered labels are back instantly.
    private(set) var remoteAlias: String?
    /// Distinct remote voices in the system channel's latest publish.
    /// A second voice vetoes the provisional one-on-one alias, even before
    /// ASR has committed that person's words.
    private var latestRemoteLabels: Set<String> = []
    /// The system channel's latest full segment publish (rename-remapped) —
    /// the merge suggestion's overlap veto reads speech timing from it.
    private var latestSystemSegments: [SpeakerSegment] = []
    /// Exactly one participant confirmed for THIS call seeds the remote name.
    private var preCallRemoteName: String?
    private var participantsConfirmedForSession = false
    /// The context the ended call ran with, kept for its notes: Stop clears
    /// the goal for the next call before the notes are written.
    private var endedSessionContext: PreCallContext?
    private var reviewContext: PreCallContext { endedSessionContext ?? sessionContext }
    /// Keep the form's last-used values available for editing, but don't
    /// pass yesterday's guests to coaching prompts or saved meeting metadata.
    private var sessionContext: PreCallContext {
        var context = preCallContext
        if !participantsConfirmedForSession { context.participants = [] }
        return context
    }

    /// Signal types sharpened by the active focus goals (set per session).
    private var focusTypes: Set<NudgeType> = []
    /// A meeting's relationship to the local model, over its whole lifetime.
    ///
    /// Every state carries the session's UUID so a continuation resuming after
    /// an await can tell whether it still belongs to the meeting in progress.
    /// Activation is asynchronous — it waits for capture, refreshes the model
    /// list, reads memory and preloads — and any of those awaits can outlive a
    /// Stop or be overtaken by a new session.
    ///
    /// - `preparing`: capture is up, the model question is still open. No LLM
    ///   call may happen yet, including a recap.
    /// - `deterministic`: settled. Nothing safe can be loaded, so this meeting
    ///   makes no LLM calls at all. Binding through the recap.
    /// - `pinned`: this exact model is resident, and is the only one the
    ///   heartbeat, name inference, recap and unload may name.
    enum SessionModelState: Equatable {
        case preparing(UUID)
        case deterministic(UUID)
        case pinned(UUID, String)

        var sessionID: UUID {
            switch self {
            case .preparing(let id), .deterministic(let id): return id
            case .pinned(let id, _): return id
            }
        }

        /// The resident model, or nil while preparing or when deterministic.
        var pinnedModel: String? {
            if case .pinned(_, let model) = self { return model }
            return nil
        }
    }

    private(set) var sessionModelState: SessionModelState?

    /// Why coaching is running without an LLM this session, in words the
    /// banner can show. Set only for degraded causes the user didn't choose
    /// (low memory, engine down, load failure) — mock mode and the
    /// AI-coaching toggle stay silent, they're not failures. nil while preparing,
    /// pinned, or deterministic-by-choice.
    struct BasicModeNotice: Equatable {
        /// Short cause for the headline, e.g. "low memory".
        let cause: String
        /// One-sentence detail with the fix, for the expanded banner.
        let detail: String
        /// True when memory was the blocker — the banner offers to download
        /// the small fallback model iff it would actually have helped.
        var lowMemory: Bool = false
    }
    private(set) var basicModeNotice: BasicModeNotice?

    /// The low-memory banner's "Turn off AI coaching" action: once the user
    /// makes the degradation a choice, the notice has nothing left to say —
    /// the session is already deterministic.
    func dismissBasicModeNotice() {
        basicModeNotice = nil
    }

    // MARK: Memory-pressure tip (🐢)

    /// True while the mid-call "turn off AI coaching" tip should show.
    /// Armed only while a model is pinned: the tip claims the LLM's memory,
    /// so it must only appear when the LLM is actually resident.
    private(set) var memoryPressureTipVisible = false
    private var pressureSource: DispatchSourceMemoryPressure?
    private var pressureTipDeclinedThisSession = false
    /// Three "Keep it on" answers across sessions mean the user has decided;
    /// stop suggesting forever.
    static let pressureTipDeclinesKey = "memoryPressureTipDeclines"

    /// Free memory left after the model loads under which the tip shows
    /// immediately, without waiting for a pressure event — the "this call is
    /// starting tight" case. This early warning is intentionally above the
    /// post-capture admission reserve; a small model may load but warrant a tip.
    private static let postPinFreeGBFloor = 2.0

    private func startMemoryPressureWatch() {
        guard UserDefaults.standard.integer(forKey: Self.pressureTipDeclinesKey) < 3 else { return }
        if let free = Self.availableMemoryGB(), free < Self.postPinFreeGBFloor {
            memoryPressureTipVisible = true
            mclog("[Pressure] Tip shown at pin: only \(String(format: "%.1f", free)) GB free after model load")
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical],
                                                             queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, self.isLive, !self.pressureTipDeclinedThisSession,
                  case .pinned = self.sessionModelState else { return }
            if !self.memoryPressureTipVisible {
                self.memoryPressureTipVisible = true
                mclog("[Pressure] System memory pressure while model pinned — tip shown")
            }
        }
        source.activate()
        pressureSource = source
    }

    private func stopMemoryPressureWatch() {
        pressureSource?.cancel()
        pressureSource = nil
        memoryPressureTipVisible = false
    }

    /// "Keep it on": quiet for the rest of this session, and forever after
    /// the third decline.
    func declineMemoryPressureTip() {
        pressureTipDeclinedThisSession = true
        memoryPressureTipVisible = false
        let declines = UserDefaults.standard.integer(forKey: Self.pressureTipDeclinesKey) + 1
        UserDefaults.standard.set(declines, forKey: Self.pressureTipDeclinesKey)
    }

    /// The tip's accept path: persist the choice for future sessions AND
    /// free the memory now. Unloading mid-meeting is fine — the activation
    /// invariant only forbids *loading* mid-meeting (decisions.md) — so the
    /// session steps down to the deterministic coach it already knows.
    func shedSessionModel(settings: SettingsViewModel?) {
        settings?.semanticCoachEnabled = false
        stopMemoryPressureWatch()
        guard case .pinned(let sessionID, _) = sessionModelState else { return }
        let ended = sessionModelState
        sessionModelState = .deterministic(sessionID)
        semanticTask?.cancel()
        semanticTask = nil
        semanticCoach = nil
        nameInference = nil
        Task { [weak self] in await self?.releaseSessionModel(ended) }
        mclog("[Session] Shed AI model mid-call — deterministic for the rest of this session")
    }

    // Seams for the four things this lifecycle cannot do in a test: read this
    // machine's free memory, and load, unload or query a model in a live engine.
    // Production wiring is the default; the session harness substitutes them
    // so preload failure, memory pressure and cancellation are exercised
    // exactly rather than depending on what the test machine happens to have.
    // Defaults are nonisolated statics, not inline closures: an inline
    // closure touching the OllamaClient actor is an actor-isolated default
    // value in a @MainActor type, which strict concurrency rejects.
    /// Free memory heuristic, in GB. nil = unreadable.
    static var availableMemoryGB: () -> Double? = liveAvailableMemoryGB
    /// Loads a model. Returns an error string, or nil on success.
    static var preloadModel: (String) async -> String? = livePreload
    /// Frees a model if it is resident.
    static var unloadModel: (String) async -> Void = liveUnload
    @ObservationIgnored private var reviewGenerationID = UUID()
    /// Identifies the meeting in memory from its start until the next one
    /// starts (or it is deleted). Unlike `reviewGenerationID`, generating
    /// notes does not change it.
    @ObservationIgnored private var sessionToken = UUID()

    /// Runs the post-call review prompt against the resolved model.
    static var completeReview: (String, String, String) async throws -> String = liveCompleteReview

    nonisolated static func liveAvailableMemoryGB() -> Double? { ModelMemory.availableGB }
    nonisolated static func livePreload(_ model: String) async -> String? {
        await OllamaClient(model: model, numCtx: 4096).preload()
    }
    nonisolated static func liveUnload(_ model: String) async {
        await OllamaClient(model: model).unloadIfLoaded()
    }
    nonisolated static func liveCompleteReview(_ model: String,
                                               _ system: String,
                                               _ user: String) async throws -> String {
        // The same budget the prompt was trimmed to, so the window always
        // fits the transcript it was given (ReviewBudget). Post-call only —
        // ASR and the in-call runner are already gone.
        let budget = ReviewBudget.forModel(model)
        return try await AIClient(model: model, timeout: budget.timeout,
                                  numCtx: budget.numCtx, numPredict: budget.numPredict)
            .complete(system: system, user: user)
    }

    /// The meeting currently in progress. Set at start, cleared at Stop —
    /// every continuation compares against it before touching state, so a
    /// stopped or replaced session cannot pin a model or start a heartbeat.
    private var currentSessionID: UUID?

    /// The in-flight activation, held so Stop (or a replacing session) can
    /// cancel it rather than racing it.
    private var activationTask: Task<Void, Never>?

    /// Coach inputs captured at startLive, consumed once capture is up. Tier 2
    /// can only be armed after the memory reading is meaningful, but its
    /// rubric-derived inputs are computed with the rest of session setup.
    private var pendingCoachSetup: (tuning: RubricTuning,
                                    customSignals: [CustomSemanticSignal],
                                    noteExamples: [String: [SignalExample]])?

    /// Held across the session so stopLive can auto-generate the recap —
    /// weak: both outlive sessions anyway, and the VM must never keep an
    /// app-level object alive.
    private weak var lastSettings: SettingsViewModel?
    private weak var lastOllamaManager: OllamaManager?
    /// Stashed at stop (the capture manager is torn down before save) so
    /// the saved session records which transcription engine actually ran.
    private var sessionEngineLabel: String?

    var elapsedFormatted: String {
        let mm = Int(elapsedTime) / 60
        let ss = Int(elapsedTime) % 60
        return String(format: "%02d:%02d", mm, ss)
    }

    var hasSession: Bool {
        !nudges.isEmpty || !utterances.isEmpty
    }

    /// Most recent text heard (for status display)
    var lastHeard: String {
        guard let last = utterances.last else { return "" }
        let preview = last.text.prefix(60)
        return "[\(last.speaker)] \(preview)\(last.text.count > 60 ? "..." : "")"
    }

    /// All utterances joined into one flowing transcript
    var fullTranscript: String {
        utterances.map(\.text).joined(separator: " ")
    }

    // MARK: - Start / Stop

    /// `participantsConfirmed` means the user just filled in (or accepted)
    /// the pre-call form for THIS call. Only then is the participant list
    /// treated as the guest list for enrollment scoping — `preCallContext`
    /// deliberately survives a session ("last-used context"), so the
    /// formless start paths would otherwise scope every future call to some
    /// earlier meeting's guests.
    func startLive(context: PreCallContext, settings: SettingsViewModel? = nil,
                   ollamaManager: OllamaManager? = nil,
                   participantsConfirmed: Bool = false) {
        guard !isLive else { return }
        // Free tier: the 4th meeting of a week (after the first week) is
        // refused before any capture starts; FreeTier raises the unlock sheet.
        guard FreeTier.shared.allowMeetingStart() else {
            status = "Free meetings used this week"
            return
        }

        isDemo = false
        // The team Private switch is per meeting.
        UserDefaults.standard.removeObject(forKey: "teamPrivateMeeting")
        let resolvedLanguage = (settings?.meetingLanguage ?? MeetingLanguageSelection.current).resolved()
        preCallContext = context
        // Untimed call + a default length in Settings = the user wants the
        // time nudges on every call without filling the form each time.
        if preCallContext.scheduledDurationMinutes == 0,
           let defaultMinutes = settings?.defaultMeetingMinutes, defaultMinutes > 0 {
            preCallContext.scheduledDurationMinutes = defaultMinutes
        }
        // Questions still in the legacy standing paste (moved beside Start
        // as prepared questions; see adoptStandingQuestions) join any
        // per-call ones from the form. Both are consumed by the session —
        // stopLive clears them so the next call starts with a fresh list.
        let standing = (UserDefaults.standard.string(forKey: "plannedQuestionsText") ?? "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for q in standing where !preCallContext.plannedQuestions.contains(q) {
            preCallContext.plannedQuestions.append(q)
        }

        // The active rubric tunes the deterministic monitors and defines any
        // custom semantic signals. Missing/invalid rubric = stock behavior.
        let rubric = (try? settings?.loadRubricOrDefault()) ?? .builtInDefault

        // Focus goals: focused signals get modestly more sensitive (merged
        // into the tuning here so the engine stays rubric-agnostic) and win
        // overlay contention below. Both multipliers are boosted — most
        // monitors expose only a cooldown knob, and the semantic coach
        // scales its per-signal cooldowns from the same value.
        focusTypes = FocusGoals.activeTypes()
        var tuning = rubric.builtins
        for type in focusTypes {
            var t = tuning[type.rawValue] ?? SignalTuning()
            t.thresholdMultiplier *= FocusGoals.sensitivityBoost
            t.cooldownMultiplier *= FocusGoals.sensitivityBoost
            tuning[type.rawValue] = t
        }
        // Coaching-note emphasis: signal types the user's saved notes call
        // out get modestly more sensitive — same mechanism as focus goals,
        // gentler boost. The notes themselves also feed the semantic coach
        // as few-shot examples below.
        let noteExamples = TrainingStore.examplesByType()
        for type in TrainingStore.emphasizedTypes() where !focusTypes.contains(type) {
            var t = tuning[type.rawValue] ?? SignalTuning()
            t.thresholdMultiplier *= TrainingStore.sensitivityBoost
            t.cooldownMultiplier *= TrainingStore.sensitivityBoost
            tuning[type.rawValue] = t
        }
        if !noteExamples.isEmpty {
            mclog("[Training] Session tuned by coaching notes: \(noteExamples.keys.sorted().joined(separator: ", "))")
        }

        // Tier-2 semantic coaching: progressive enhancement. Runs iff a
        // local model is actually available (or mock mode); a Mac with no
        // model gets the deterministic coach with no ritual — but a
        // *degraded* fallback (low memory, engine down) is named in a banner
        // via basicModeNotice, because a silent one reads as "the app is
        // broken" mid-meeting. semanticCoachEnabled is the user-facing
        // "AI coaching" toggle (defaults true); off is a chosen
        // transcript-first mode and stays silent like mock mode.
        // An unchecked model list stays optimistic — the heartbeat degrades
        // gracefully if the engine turns out to be empty.
        // Tier 2 is armed after capture is up — see activateSessionModel.
        // Resolving the model here would read memory before Parakeet and the
        // diarizer load, i.e. before the biggest new tenant of this meeting
        // has arrived, and would have to guess at their cost instead of
        // measuring what is left once they are resident.
        semanticCoach = nil
        nameInference = nil
        // Replacing a session: cancel its activation and free its model before
        // this meeting starts loading one of its own.
        let replaced = sessionModelState
        activationTask?.cancel()
        activationTask = nil
        if replaced != nil {
            Task { [weak self] in await self?.releaseSessionModel(replaced) }
        }
        let sessionID = UUID()
        currentSessionID = sessionID
        sessionModelState = .preparing(sessionID)
        basicModeNotice = nil
        pendingCoachSetup = (tuning, rubric.customSemanticSignals, noteExamples)

        // Kept for the auto-recap on Stop — every session should end with
        // a summary without anyone pressing a button.
        lastSettings = settings
        lastOllamaManager = ollamaManager

        resetSessionState()
        participantsConfirmedForSession = participantsConfirmed || nextCallPrepared
        endedSessionContext = nil
        signalEngine = SignalEngine(
            context: sessionContext,
            tuning: tuning,
            languageMode: resolvedLanguage.isEnglish ? .fullEnglish : .multilingualSafe)
        sessionLanguage = resolvedLanguage
        // Last-used context survives Stop, but it is not evidence of who's
        // here today. Only a guest list confirmed for this call may name
        // unassigned remote speech or justify a one-on-one merge suggestion.
        let participantNames = preCallContext.participants
            .map { $0.name.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        preCallRemoteName = participantsConfirmedForSession && participantNames.count == 1 ? participantNames[0] : nil
        recomputeRemoteAlias()
        status = resolvedLanguage.isEnglish
            ? "Starting — coaching loaded"
            : "Starting — multilingual coaching loaded"
        // A new meeting has no post-session state yet. Leaving the previous
        // Stop's flag up meant the next Stop set true→true, so the window
        // never routed to the just-ended meeting's notes. Clear the saved
        // path too: an empty meeting saves nothing, and must not route to
        // (or auto-recap over) the previous meeting's file.
        showPostSession = false
        savedPath = nil
        isLive = true

        let manager = AudioCaptureManager(language: resolvedLanguage)
        // One vocabulary list serves both engines: canonical terms bias
        // SFSpeech recognition; the normalizer repairs the output where the
        // engine takes no hints (Parakeet). Custom terms come from the
        // transcript's "Fix a misheard term" flow and Settings → General.
        let vocabulary = VocabularyNormalizer(
            customText: UserDefaults.standard.string(forKey: "customVocabularyText") ?? "",
            foldVietnameseArtifacts: resolvedLanguage.shouldFoldVietnameseArtifacts)
        manager.contextualHints = sessionContext.vocabularyHints + vocabulary.canonicals
        // Saved voices are candidates only when the user confirms who is
        // attending THIS call. The last-used form is not attendance evidence.
        manager.expectedParticipants = participantsConfirmedForSession ? participantNames : []
        manager.vocabulary = vocabulary
        captureManager = manager

        manager.onUtterance = { [weak self] utterance in
            guard let self, self.currentSessionID == sessionID else { return }
            self.insertUtterance(utterance)
            mclog("[VM] utterance #\(self.utterances.count): [\(utterance.speaker)] \(utterance.text.prefix(60))")
            // Evaluate on each new utterance for immediate talk-time detection
            self.runSignalEvaluation()
        }

        manager.onPartialText = { [weak self] speaker, text in
            guard let self, self.currentSessionID == sessionID else { return }
            if speaker == "Them" { self.lastRemotePartial = text.isEmpty ? .distantPast : Date() }
            if text.isEmpty {
                let previous = self.livePartials.removeValue(forKey: speaker)
                self.partialSince[speaker] = nil
                if speaker == "Them", previous != nil {
                    // The commit and partial clear arrive in separate callbacks.
                    // Recheck promptly once both have reached the main actor.
                    Task { [weak self] in
                        await Task.yield()
                        guard let self, self.currentSessionID == sessionID else { return }
                        self.runSignalEvaluation()
                    }
                }
            } else {
                self.livePartials[speaker] = text
                if self.partialSince[speaker] == nil { self.partialSince[speaker] = self.elapsedTime }
                self.overlaySpeaker = speaker
                self.overlaySpeechAt = Date()
            }
        }

        manager.onSpeakerSegments = { [weak self] channel, segments in
            self?.applyDiarization(segments, channel: channel)
        }

        manager.onStatus = { [weak self] msg in
            guard let self, self.nudges.isEmpty else { return }
            self.status = msg
        }

        manager.onMicWarning = { [weak self] warning in
            guard let self, self.currentSessionID == sessionID else { return }
            if warning?.cause != self.dismissedMicWarningCause {
                self.dismissedMicWarningCause = nil
            }
            self.micWarning = self.dismissedMicWarningCause == nil ? warning : nil
        }

        manager.onOutputRoute = { [weak self] onSpeakers in
            guard let self, self.currentSessionID == sessionID else { return }
            self.speakerBleed.update(onSpeakers: onSpeakers)
        }

        manager.onSystemAudioLost = { [weak self] in
            // Flip live state too (isMicOnly was sampled once at start) so
            // the arbiter regains mic-only's unlimited end veto.
            self?.micOnly = true
            self?.stopVisualSpeakerAssistance()
        }

        manager.onSystemAudioRestored = { [weak self] in
            guard let self, self.currentSessionID == sessionID else { return }
            self.micOnly = false
        }

        captureStartTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await manager.start()
            } catch {
                guard self.currentSessionID == sessionID, self.isLive,
                      !Task.isCancelled else {
                    manager.stop()
                    return
                }
                self.error = error.localizedDescription
                self.status = "Failed"
                self.isLive = false
                self.captureStartTask = nil
                return
            }
            guard self.currentSessionID == sessionID, self.isLive,
                  !Task.isCancelled else {
                manager.stop()
                return
            }
            self.captureStartTask = nil
            micOnly = manager.isMicOnly
            appleCallCapture = manager.isAppleCall
            usedFallbackEngine = manager.transcriptionEngine == .sfSpeech
            startSignalTick()
            sessionStartDate = manager.startTime
            startTimer(from: manager.startTime)
            startSilenceCheck()
            if UserDefaults.standard.bool(forKey: VisualSpeakerCapture.automaticDefaultsKey), !micOnly {
                visualSpeakerCapture.startAutomatically(sessionStart: manager.startTime, canStart: { [weak self] in
                    guard let self else { return false }
                    return self.isLive && !self.isDemo && !self.micOnly
                        && self.currentSessionID == sessionID
                        && UserDefaults.standard.bool(forKey: VisualSpeakerCapture.automaticDefaultsKey)
                }, wantsMore: { [weak self] in
                    // Keep sampling while a remote voice has no name yet.
                    self?.latestRemoteLabels.contains {
                        $0.wholeMatch(of: SpeakerNameInference.unnamedPattern) != nil
                    } ?? false
                }, onObservation: { [weak self] in
                    self?.refreshVisualSpeakerSuggestions()
                })
            }
            // Capture (and with it Parakeet + the diarizer) is resident now,
            // so free memory finally reflects this meeting's real baseline.
            activationTask = Task { [weak self] in
                await self?.activateSessionModel(sessionID: sessionID,
                                                 settings: settings,
                                                 ollamaManager: ollamaManager)
            }
        }
    }

    /// Settle this meeting's model, after capture is up and against real free
    /// memory. Runs exactly once per session and ends in `.deterministic` or
    /// `.pinned` — never back in `.preparing`.
    ///
    /// The preload is the authority, not an optimisation: it is the only step
    /// that knows whether the model actually loaded. A failed preload steps
    /// down to the next smaller installed rung and tries again; only when
    /// every candidate is exhausted — or the model is missing, size unknown,
    /// memory short, engine down — does the session settle deterministic, and
    /// no coach object is created. Nothing may cold-load a model later; a
    /// heartbeat pulling multiple gigabytes in at minute one is the freeze
    /// this exists to stop.
    ///
    /// Every continuation after an await re-checks the session UUID, because
    /// Stop or a replacing session can land in any of these gaps.
    private func activateSessionModel(sessionID: UUID,
                                      settings: SettingsViewModel?,
                                      ollamaManager: OllamaManager?) async {
        let setup = pendingCoachSetup
        pendingCoachSetup = nil

        func stillCurrent() -> Bool { currentSessionID == sessionID && !Task.isCancelled }

        func settleDeterministic(_ reason: String, notice: BasicModeNotice? = nil) {
            guard stillCurrent() else { return }
            sessionModelState = .deterministic(sessionID)
            semanticCoach = nil
            nameInference = nil
            basicModeNotice = notice
            mclog("[Session] Deterministic coaching — \(reason)")
        }

        guard stillCurrent() else { return }
        guard let setup, let settings, let ollamaManager else {
            return settleDeterministic("no engine or settings")
        }
        // Sample-coach mode never builds a real coach or touches an LLM.
        guard !settings.useMock else { return settleDeterministic("sample-coach mode") }
        guard settings.semanticCoachEnabled else {
            return settleDeterministic("semantic coaching disabled")
        }

        if settings.usesCloudAI {
            let candidate = settings.effectiveModel
            sessionModelState = .pinned(sessionID, candidate)
            semanticCoach = SemanticCoach(model: candidate, tuning: setup.tuning,
                                          customSignals: setup.customSignals, noteExamples: setup.noteExamples)
            nameInference = SpeakerNameInference(model: candidate)
            startSemanticHeartbeat(ollamaManager: ollamaManager, settings: settings)
            return
        }

        // The ladder can only step down to something installed, so the list
        // has to be current before memory is even consulted.
        await settings.refreshModels()
        guard stillCurrent() else { return }

        guard let availableGB = Self.availableMemoryGB() else {
            return settleDeterministic("free memory unreadable")
        }
        let candidates = ModelMemory.candidatesForCurrentMemory(
            chosen: settings.effectiveModel,
            installed: settings.availableModels,
            availableGB: availableGB,
            headroomGB: ModelMemory.postCaptureHeadroomGB)
        guard !candidates.isEmpty else {
            return settleDeterministic(
                String(format: "%.1f GB free fits nothing installed", availableGB),
                notice: .init(
                    cause: "low memory",
                    detail: String(format: "About %.1f GB of memory is available — below the safety budget for your installed models, including runtime overhead and room for growth. Close some apps, then start a new session to retry AI coaching.",
                                   availableGB),
                    lowMemory: true))
        }

        guard await ollamaManager.ensureRunning() else {
            return settleDeterministic(
                "engine unavailable",
                notice: .init(cause: "AI engine unavailable",
                              detail: "The local AI engine didn't start, so this session uses built-in signals only."))
        }
        guard stillCurrent() else { return }

        // The heuristic is a snapshot and the OOM verdict is the engine's:
        // when a preload fails, step down to the next smaller installed rung
        // instead of giving up. Still all at session start — no candidate is
        // ever cold-loaded mid-meeting.
        var pinned: String?
        var lastError = ""
        for candidate in candidates {
            if let error = await Self.preloadModel(candidate) {
                lastError = "preload of \(candidate) failed: \(error)"
                mclog("[Session] \(lastError)\(candidate == candidates.last ? "" : " — trying smaller")")
                guard stillCurrent() else { return }
                continue
            }
            pinned = candidate
            break
        }
        guard let candidate = pinned else {
            return settleDeterministic(
                lastError,
                notice: .init(cause: "low memory",
                              detail: "No installed AI model could load into memory. Close some apps and restart the session for full coaching.",
                              lowMemory: true))
        }
        // The preload landed but the meeting moved on underneath it. Free the
        // runner rather than leaving it for a session that no longer exists.
        guard stillCurrent() else {
            await Self.unloadModel(candidate)
            mclog("[Session] Discarded \(candidate) — session ended during preload")
            return
        }
        // The AI-coaching toggle can flip off between the guard at the top
        // and the preload landing — shedSessionModel finds nothing pinned
        // then, so honor the choice here or the UI shows "off" over a
        // running model.
        guard settings.semanticCoachEnabled else {
            await Self.unloadModel(candidate)
            return settleDeterministic("AI coaching turned off during activation")
        }

        sessionModelState = .pinned(sessionID, candidate)
        semanticCoach = SemanticCoach(model: candidate,
                                      tuning: setup.tuning,
                                      customSignals: setup.customSignals,
                                      noteExamples: setup.noteExamples)
        // Same engine, separate cadence: propose real names for diarized
        // speakers from transcript evidence ("thanks Sarah").
        nameInference = SpeakerNameInference(model: candidate)
        startSemanticHeartbeat(ollamaManager: ollamaManager, settings: settings)
        startMemoryPressureWatch()
        mclog("[Session] Pinned \(candidate)")
    }

    /// The one place a session's model is released. Called from every exit:
    /// the normal recap, a failed activation, an empty session, cancellation
    /// at Stop, and a session replaced by a new one. Safe to call with a
    /// state that never pinned anything.
    private func releaseSessionModel(_ state: SessionModelState?) async {
        guard let model = state?.pinnedModel, AIConfiguration.cloud(from: model) == nil else { return }
        await Self.unloadModel(model)
        mclog("[Session] Released \(model)")
    }

    func stopLive() {
        // Kept for the final speaker pass: stopping clears the capture's own.
        endedVisualObservations = visualSpeakerCapture.observations
        stopVisualSpeakerAssistance()
        isLive = false
        // Invalidate the session before anything else: an activation still
        // mid-refresh or mid-preload checks this on its next continuation and
        // stands down instead of pinning a model for a meeting that ended.
        currentSessionID = nil
        activationTask?.cancel()
        activationTask = nil
        captureStartTask?.cancel()
        captureStartTask = nil
        sessionEngineLabel = captureManager?.engineLabel
        captureManager?.stop()
        // Short mic lines still waiting out the speaker-bleed check are real
        // until proven otherwise: in before the save, like the partials below.
        for u in captureManager?.drainHeldShortLines() ?? [] {
            insertUtterance(u)
        }
        // Lines recognized but not delivered yet. The pending line of that
        // speaker is the preview of the same words, so it goes.
        for u in captureManager?.drainUndelivered() ?? [] {
            livePartials[u.speaker] = nil
            insertUtterance(u)
        }
        // Kept (not nil'd into oblivion) so a rename from the post-session
        // view can still reach the diarizers' collected voice clips.
        endedCaptureManager = captureManager
        captureManager = nil
        demoTask?.cancel()
        demoTask = nil
        signalTickTask?.cancel()
        signalTickTask = nil
        semanticTask?.cancel()
        semanticTask = nil
        semanticCoach = nil
        nameInference = nil
        stopMemoryPressureWatch()
        pressureTipDeclinedThisSession = false
        timerTask?.cancel()
        timerTask = nil
        silenceCheckTask?.cancel()
        silenceCheckTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        showSilenceWarning = false
        // Commit whatever the recognizers were still holding: clearing the
        // partials outright dropped the final words before Stop from the
        // transcript and the saved session — and left a short session's
        // pane looking empty (nothing committed yet -> empty state).
        for (speaker, text) in livePartials
        where !text.trimmingCharacters(in: .whitespaces).isEmpty {
            let row = pendingRow(speaker, text)
            insertUtterance(row)
            if !isDemo { provisionalRows[row.id] = speaker }
        }
        livePartials = [:]
        partialSince = [:]
        // With both channels complete: drop "You" text that repeats what the
        // far side was saying at that moment (speaker bleed the live filter
        // could not judge yet) and rejoin sentences an interjection split.
        // Before the turns, the save and the notes, so all three agree.
        if !isDemo, !utterances.isEmpty {
            let cleaned = TranscriptReconciler.finalize(
                utterances, dualChannel: !micOnly,
                pinned: userLabeledRows.union(provisionalRows.keys))
            if cleaned.echoWordsRemoved > 0 || cleaned.sentencesRejoined > 0 {
                utterances = cleaned.utterances
                transcriptCleanedAtStop = cleaned.echoWordsRemoved > 0
                mclog("[VM] Stop-time transcript pass: removed \(cleaned.echoWordsRemoved) echoed word(s), rejoined \(cleaned.sentencesRejoined) sentence(s)")
            }
        }
        // The transcript pane renders TURNS, and turns only rebuild during
        // live evaluation — so words committed since the last tick (plus
        // the partials just flushed) vanished from view the instant the
        // session stopped. Coalesce the full record once before it freezes.
        if !utterances.isEmpty {
            var builder = TurnBuilder()
            builder.rebuild(utterances)
            turns = builder.turns
            // Echo removed above was credited to "You" as talk time.
            if transcriptCleanedAtStop {
                transcriptCleanedAtStop = false
                talkStats.update(turns: turns, elapsed: elapsedTime)
            }
        }
        status = "Stopped"

        // Demo sessions leave no trace: no save, no threshold adaptation.
        if isDemo {
            status = "Demo stopped"
            let ended = sessionModelState
            sessionModelState = nil
            Task { [weak self] in await self?.releaseSessionModel(ended) }
            return
        }

        // Process feedback to adapt thresholds for next session
        AdaptiveThresholds.processSessionFeedback(nudges)

        saveSession()
        // The live Private switch (team members): this meeting's notes stay
        // off the team page. TeamSpace listens; the switch resets per meeting.
        if UserDefaults.standard.bool(forKey: "teamPrivateMeeting") {
            UserDefaults.standard.removeObject(forKey: "teamPrivateMeeting")
            if let savedPath {
                NotificationCenter.default.post(name: Notification.Name("MeetMouse.meetingSavedPrivate"),
                                                object: nil, userInfo: ["path": savedPath])
            }
        }

        // Counts toward the free tier's weekly allowance. Same emptiness
        // guard as the transcript itself: a mis-click session with no words
        // isn't a meeting.
        if !utterances.isEmpty {
            FreeTier.shared.recordMeeting()
        }

        // Questions and the goal are per-meeting: they were just written
        // into the session file, so clear them for the next call (a stale
        // goal would otherwise steer the next meeting's coaching and notes
        // without being shown anywhere). Participants stay as the form's
        // last-used values; they only apply when confirmed for a call.
        endedSessionContext = sessionContext
        preCallContext.plannedQuestions = []
        preCallContext.meetingGoal = ""
        UserDefaults.standard.removeObject(forKey: "plannedQuestionsText")
        nextCallPrepared = false

        showPostSession = true
        finishAfterStop()
    }

    /// Start the speaker check and notes together. Only verified notes
    /// reach the file, title, and team sharing queue.
    private func finishAfterStop() {
        let settings = lastSettings, ollamaManager = lastOllamaManager
        guard !utterances.isEmpty, let manager = endedCaptureManager else {
            if let settings, let ollamaManager {
                generateReview(ollamaManager: ollamaManager, settings: settings)
            } else {
                // No recap will run, so nothing else will free the model.
                let ended = sessionModelState
                sessionModelState = nil
                Task { [weak self] in await self?.releaseSessionModel(ended) }
            }
            return
        }
        // Identifies this ended meeting until the next one starts.
        let generation = sessionToken
        let endedPath = savedPath
        // A recap is in the file before anything waits, so a meeting whose
        // session moves on (or whose AI is not set up) is never left with
        // no notes at all. AI notes replace it.
        if let endedPath, let content = try? String(contentsOfFile: endedPath, encoding: .utf8) {
            let recap = instantReview(durationMinutes: max(1, Int(elapsedTime) / 60))
            try? MeetingNotesFile.replacingReview(in: content, with: recap)
                .write(toFile: endedPath, atomically: true, encoding: .utf8)
        }
        let finalWords = Task { [weak self] in
            let words = await Self.finalWords(from: manager)
            guard let self, self.sessionToken == generation else { return }
            self.applyFinalWords(words)
            self.finalWordsPending = false
        }
        finalWordsPending = true
        finalWordsTask = finalWords
        let pass = Task { [weak self] in
            await finalWords.value
            let finals = await manager.finalSpeakerPass()
            guard let self, !Task.isCancelled else { return }
            guard self.sessionToken == generation else {
                if !finals.isEmpty {
                    mclog("[VM] Final speaker pass finished after the next meeting started; saved transcript keeps its live labels")
                }
                return
            }
            self.applyFinalSpeakerPass(finals)
        }
        guard let settings, let ollamaManager else {
            let ended = sessionModelState
            sessionModelState = nil
            Task { [weak self] in await self?.releaseSessionModel(ended) }
            return
        }
        let verification = Task {
            await Self.wait(for: pass, upTo: FinalSpeakerPass.notesWaitSeconds)
            if pass.isCancelled { manager.cancelFinalSpeakerPass() }
        }
        generateReview(ollamaManager: ollamaManager, settings: settings,
                       speakerPass: verification, finalWords: finalWords)
    }

    /// How long the last words may take. One pass is well under a second;
    /// this only matters when the recognizer is stuck.
    private static let finalWordsSeconds: TimeInterval = 5

    private static func finalWords(from manager: AudioCaptureManager) async -> [Utterance] {
        final class Box: @unchecked Sendable { var words: [Utterance] = [] }
        let box = Box()
        let flush = Task { @MainActor in box.words = await manager.finishTranscription() }
        await wait(for: flush, upTo: finalWordsSeconds)
        return box.words
    }

    /// Quitting: the transcript is saved, but its last words may still be
    /// on their way (bounded, see finalWordsSeconds).
    func waitForFinalWords() async {
        await finalWordsTask?.value
    }

    /// A pending line as a transcript row, from when it appeared until now.
    private func pendingRow(_ speaker: String, _ text: String) -> Utterance {
        // The preview shows up about a second into the speech.
        let start = max(0, (partialSince[speaker] ?? elapsedTime) - 1)
        let previousEnd = utterances.last { $0.speaker == speaker }?.endT ?? 0
        return Utterance(t: max(start, min(previousEnd, elapsedTime)), speaker: speaker,
                         text: text, endT: elapsedTime)
    }

    /// The recognizers' last pass covers the pending lines saved at Stop
    /// plus whatever was said after them: put it in their place, in the
    /// transcript and the saved file.
    private func applyFinalWords(_ words: [Utterance]) {
        let provisional = provisionalRows
        provisionalRows = [:]
        guard !isLive, savedPath != nil, !words.isEmpty || !provisional.isEmpty else { return }
        var labels: [String: String] = [:]
        var settled: Set<String> = []
        for (id, speaker) in provisional where words.contains(where: { $0.speaker == speaker }) {
            guard let i = utterances.firstIndex(where: { $0.id == id }) else {
                // Edited since Stop: the user's version stands.
                settled.insert(speaker)
                continue
            }
            if userLabeledRows.remove(id) != nil { labels[speaker] = utterances[i].speaker }
            utterances.remove(at: i)
        }
        let before = utterances.count
        for var word in words where !settled.contains(word.speaker) {
            if let label = labels[word.speaker] {
                word.speaker = label
                userLabeledRows.insert(word.id)
            }
            insertUtterance(word)
        }
        let added = utterances.count - before
        if added > 0, !latestSystemSegments.isEmpty {
            applyDiarization(latestSystemSegments, channel: .system)
        }
        let cleaned = TranscriptReconciler.finalize(
            utterances, dualChannel: !micOnly, pinned: userLabeledRows)
        guard added > 0 || cleaned.echoWordsRemoved > 0 || cleaned.sentencesRejoined > 0 else { return }
        utterances = cleaned.utterances
        var builder = TurnBuilder()
        builder.rebuild(utterances)
        turns = builder.turns
        talkStats.update(turns: turns, elapsed: elapsedTime)
        rewriteSavedTranscript()
        mclog("[VM] Final words: \(added) line(s) after Stop")
    }

    /// Wait for `task`, but no longer than `seconds`.
    private static func wait(for task: Task<Void, Never>, upTo seconds: TimeInterval) async {
        final class Once: @unchecked Sendable { var fired = false }
        let once = Once()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                await task.value
                if !once.fired { once.fired = true; continuation.resume() }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if !once.fired {
                    task.cancel() // a late relabel would invalidate the published notes
                    once.fired = true
                    continuation.resume()
                }
            }
        }
    }

    /// The whole-call pass's speakers replace the live ones: transcript,
    /// turns and the saved file. Names read from speaker snapshots are
    /// matched again, since the voices they were matched to have changed.
    private func applyFinalSpeakerPass(_ finals: [(channel: DiarizationChannel, segments: [SpeakerSegment])]) {
        guard !finals.isEmpty, !isLive else { return }
        let before = utterances.map(\.speaker)
        let countBefore = utterances.count
        for pass in finals {
            applyDiarization(pass.segments, channel: pass.channel, final: true)
        }
        if UserDefaults.standard.bool(forKey: VisualSpeakerCapture.automaticDefaultsKey) {
            for match in visualNameMatches(observations: endedVisualObservations, rosters: []) {
                mclog("[VM] Speaker snapshots name \(match.label) as \(match.name) after the final pass")
                renameSpeaker(match.label, to: match.name)
            }
        }
        guard utterances.count != countBefore || utterances.map(\.speaker) != before else { return }
        var builder = TurnBuilder()
        builder.rebuild(utterances)
        turns = builder.turns
        talkStats.update(turns: turns, elapsed: elapsedTime)
        rewriteSavedTranscript()
        mclog("[VM] Final speaker pass relabeled the transcript")
    }

    /// Retry AI notes for meetings that were left with the basic recap.
    func runNotesBackfill() {
        guard let settings = lastSettings, let ollamaManager = lastOllamaManager else { return }
        Task { [weak self] in
            await NotesBackfill.run(settings: settings, ollamaManager: ollamaManager,
                                    meetingInProgress: { self?.isLive ?? false },
                                    onWritten: { path, review in
                guard let self, path == self.savedPath, !self.isGeneratingSummary else { return }
                self.meetingReview = review
                self.reviewAIError = nil
            })
        }
    }

    /// A failed automatic generation is retried shortly, then later.
    private func scheduleNotesRetries() {
        for delay in NotesBackfill.quickRetries {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                self?.runNotesBackfill()
            }
        }
    }

    // MARK: - Demo replay

    /// Replay the bundled sample meeting through the real signal pipeline at
    /// several times real speed — no mic, no permissions, no downloads. The
    /// nudge feed, overlay, and transcript behave exactly as in a live
    /// session; scripted "AI" nudges are injected at fixed timestamps.
    /// Default pacing compresses the whole script into ~15 seconds.
    func startDemo(speed: Double? = nil) {
        guard !isLive, let script = DemoScript.loadBundled() else { return }
        let speed = speed ?? max(1, script.duration / 15)

        preCallContext = PreCallContext()   // neutral context → general type
        signalEngine = SignalEngine(context: sessionContext)
        semanticCoach = nil
        nameInference = nil
        focusTypes = []   // demo choreography must not depend on user goals

        resetSessionState()
        savedPath = nil
        showPostSession = false
        isDemo = true
        isLive = true
        status = "Demo — replaying a sample meeting"

        demoTask = Task { @MainActor [weak self] in
            var pendingNudges = script.scriptedNudges
            var index = 0
            var clock: TimeInterval = 0

            while !Task.isCancelled {
                guard let self, self.isLive else { return }
                let nextUtterance = index < script.utterances.count
                    ? script.utterances[index].t : .infinity
                let nextNudge = pendingNudges.first?.t ?? .infinity
                let next = min(nextUtterance, nextNudge)
                guard next.isFinite else { break }

                try? await Task.sleep(for: .seconds(max(0, next - clock) / speed))
                guard !Task.isCancelled, self.isLive else { return }
                clock = next
                self.elapsedTime = clock

                if nextNudge <= nextUtterance {
                    let scripted = pendingNudges.removeFirst()
                    if let nudge = scripted.nudge {
                        self.nudges.append(nudge)
                        self.setActiveNudge(nudge)
                        mclog("[Demo] scripted nudge: \(nudge.type.rawValue)")
                    }
                } else {
                    self.insertUtterance(script.utterances[index])
                    index += 1
                    self.runSignalEvaluation()
                }
            }

            guard !Task.isCancelled, let self, self.isLive else { return }
            // Let the last moment land, then wrap with the instant review.
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, self.isLive else { return }
            self.elapsedTime = script.duration
            self.finishDemo()
        }
    }

    private func finishDemo() {
        isLive = false
        demoTask = nil
        status = "Demo finished — a real session looks just like this"
        meetingReview = instantReview(durationMinutes: max(1, Int(elapsedTime / 60)))
    }

    func deleteSession() {
        do { try checkpoint?.discard() }
        catch {
            self.error = "Couldn’t delete the local backup. \(error.localizedDescription)"
            return
        }
        if let path = savedPath {
            do {
                try TranscriptStore.deleteMeeting(at: URL(fileURLWithPath: path))
            } catch {
                self.error = "Couldn't delete meeting: \(error.localizedDescription)"
                return
            }
            NotesBackfill.resolve(path)
            savedPath = nil
        }
        resetSessionState()
        showPostSession = false
        status = ""
    }

    /// Clear all per-session UI state. Shared by live start, demo start,
    /// and delete — a new per-session field must reset here, in one place.
    private func resetSessionState() {
        visualSpeakerCapture.stop(reset: true)
        // The previous meeting's final speaker pass would be thrown away
        // now, and it competes with this meeting's capture.
        endedCaptureManager?.cancelFinalSpeakerPass()
        sessionToken = UUID()
        reviewGenerationID = UUID()
        isGeneratingSummary = false
        utterances = []
        turns = []
        livePartials = [:]
        partialSince = [:]
        provisionalRows = [:]
        finalWordsTask = nil
        finalWordsPending = false
        speakerNameSuggestions = []
        rejectedNameSuggestions = []
        channelLabels = [:]
        baseLabelRenames = [:]
        segmentRenames = [:]
        unboundNames = [:]
        userLabeledRows = []
        remoteAlias = nil
        latestRemoteLabels = []
        latestSystemSegments = []
        preCallRemoteName = nil
        participantsConfirmedForSession = false
        endedSessionContext = nil
        endedCaptureManager = nil
        endedVisualObservations = []
        micOnly = false
        appleCallCapture = false
        micWarning = nil
        dismissedMicWarningCause = nil
        speakerBleed = SpeakerBleedNotice()
        usedFallbackEngine = false
        leftFallbackEngine = false
        sessionLanguage = nil
        languageSwitch = nil
        isSwitchingLanguage = false
        languageTally = TranscriptLanguageDetector.Tally()
        sessionLanguageSwitched = false
        sessionStartDate = nil
        checkpoint = nil
        lastCheckpointAt = -.infinity
        nudges = []
        activeNudge = nil
        talkStats.reset()
        overlaySpeaker = nil
        overlaySpeechAt = .distantPast
        error = nil
        meetingReview = nil
        reviewAIError = nil
        askedPlannedQuestions = []
        manuallyUncheckedQuestions = []
        questionScan = QuestionScan()
        elapsedTime = 0
        backoff = NudgeBackoff()
    }

    func dismissHeadphonesNotice() {
        speakerBleed.dismiss()
    }

    func dismissMicWarning() {
        dismissedMicWarningCause = micWarning?.cause
        micWarning = nil
    }

    func dismissPostSession() {
        showPostSession = false
    }

    /// Relabel one channel's utterances with its diarized speakers —
    /// "Meeting" → "Speaker 1/2/…" (mic-only), "Them" → "Them 1/2/…"
    /// (system audio), or enrolled/renamed real names. Segments arrive
    /// incrementally and can refine earlier calls, so every pass re-derives
    /// labels for the whole diarizable history of that channel.
    ///
    /// Utterances that clearly span MORE than one diarized speaker are
    /// split at the segment boundaries — a single dominant label for a
    /// back-and-forth exchange hands every word to one person, which was
    /// the main source of attribution errors (measured ~12% of words).
    private func applyDiarization(_ segments: [SpeakerSegment], channel: DiarizationChannel,
                                  final: Bool = false) {
        // Remap stale labels from publishes that raced a rename. Not for the
        // final pass: its labels already carry every rename, and one of its
        // new voices may reuse a slot label that was renamed earlier.
        let segments = final ? segments : segments.map { seg in
            segmentRenames[seg.speaker].map {
                SpeakerSegment(speaker: $0, start: seg.start, end: seg.end)
            } ?? seg
        }
        // Track every label this channel has ever produced (including
        // renames) — a relabeled utterance must stay eligible for the
        // refined segments of later passes.
        for s in segments { channelLabels[channel, default: []].insert(s.speaker) }
        let owned = channelLabels[channel] ?? []

        // Keep audio evidence too: a second speaker can appear before
        // their words have been committed by ASR.
        if channel == .system {
            latestRemoteLabels = Set(segments.map(\.speaker))
            latestSystemSegments = segments
        }

        // Each utterance only needs the segments that can overlap it. Both
        // lists are time-sorted, so a binary-searched window replaces the
        // full-array scans that made this pass O(utterances × segments) —
        // it runs on the main thread on every publish of a long call.
        let maxSegDur = segments.reduce(0.0) { max($0, $1.end - $1.start) }

        // The diarizer republishes its full segment list every ~2 s, even
        // when nothing moved (silence, a long monologue already labeled).
        // Same segments + same utterances as the last pass ⇒ same labels:
        // skip the O(n) relabel walk on the main thread.
        if !UIPerf.legacy, let last = lastRelabelKey[channel],
           last.1 == utteranceGeneration, last.0 == segments {
            if channel == .system {
                recomputeRemoteAlias()
                maybeSuggestMerge()
                refreshVisualSpeakerSuggestions()
            }
            return
        }
        defer { lastRelabelKey[channel] = (segments, utteranceGeneration) }

        var changed = false
        var rebuilt: [Utterance] = []
        rebuilt.reserveCapacity(utterances.count)
        // Unnamed voices that turned out to own a row the user named.
        var bindings: [(voice: String, name: String)] = []
        for u in utterances {
            guard belongsToChannel(u.speaker, channel: channel, owned: owned) else {
                rebuilt.append(u)
                continue
            }
            let window = Self.overlapWindow(for: u, in: segments, maxDur: maxSegDur)
            let unbound = unboundNames[u.speaker] == channel
            if unbound || userLabeledRows.contains(u.id) {
                // The user said who this row is, so its label is settled.
                // The diarizer only gets to say which voice that was.
                if unbound, let voice = Self.dominantSpeaker(for: u, in: window),
                   voice.wholeMatch(of: SpeakerNameInference.unnamedPattern) != nil,
                   !bindings.contains(where: { $0.voice == voice || $0.name == u.speaker }) {
                    bindings.append((voice, u.speaker))
                }
                rebuilt.append(u)
                continue
            }
            // A pending line stays one row until its final text replaces it.
            if provisionalRows[u.id] == nil,
               let parts = Self.splitByDiarization(u, segments: window) {
                rebuilt.append(contentsOf: parts)
                changed = true
                continue
            }
            if let label = Self.dominantSpeaker(for: u, in: window), label != u.speaker {
                var copy = u
                copy.speaker = label
                rebuilt.append(copy)
                changed = true
            } else {
                rebuilt.append(u)
            }
        }
        // A split puts a line's later parts at their own start times, which
        // can be after lines that follow it. Everything else (insertion by
        // time, the saved file, turns) relies on start-time order.
        if changed { utterances = TranscriptReconciler.sortedByTime(rebuilt) }
        for binding in bindings {
            unboundNames[binding.name] = nil
            mclog("[VM] \(binding.voice) owns a row named \(binding.name)")
            renameSpeaker(binding.voice, to: binding.name)
            changed = true
        }
        if channel == .system {
            recomputeRemoteAlias()
            if !final { maybeSuggestMerge() }
            // After the relabel above: in automatic mode this applies names,
            // and a rename must see the transcript under its new labels.
            refreshVisualSpeakerSuggestions()
        }
        guard changed else { return }
        if var engine = signalEngine {
            engine.invalidateTurnCache()
            signalEngine = engine
        }
        // After Stop nothing evaluates: no nudge may fire into a meeting
        // that has ended. The pane still has to show the new labels.
        guard isLive else {
            var builder = TurnBuilder()
            builder.rebuild(utterances)
            turns = builder.turns
            talkStats.update(turns: turns, elapsed: elapsedTime)
            return
        }
        runSignalEvaluation()
    }

    /// Whether an utterance's current label came from this channel: the
    /// channel's base label, its slot-label form, or anything the channel's
    /// diarizer has published (enrolled names, renames).
    private func belongsToChannel(_ speaker: String, channel: DiarizationChannel,
                                  owned: Set<String>) -> Bool {
        switch channel {
        case .mic:
            return speaker == "Meeting" || speaker.hasPrefix("Speaker ")
                || owned.contains(speaker) || baseLabelRenames["Meeting"] == speaker
                || unboundNames[speaker] == .mic
        case .system:
            return speaker == "Them" || speaker.hasPrefix("Them ")
                || owned.contains(speaker) || baseLabelRenames["Them"] == speaker
                || unboundNames[speaker] == .system
        }
    }

    // MARK: - Speaker naming

    /// Rename a diarized speaker ("Them 2", "Speaker 1", or a wrong name)
    /// everywhere: transcript history, live diarizer timeline (future turns),
    /// and the voice-profile store (future sessions recognize the voice).
    func renameSpeaker(_ label: String, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != label else { return }
        // What the saved file calls this speaker, read before anything moves.
        let shown = displaySpeaker(label)
        let nameIsVoice = channelLabels.values.contains { $0.contains(name) }

        // Transcript relabels immediately — the diarizer republish path
        // also covers this, but only while live, and up to a second later.
        var changed = false
        for i in utterances.indices where utterances[i].speaker == label {
            utterances[i].speaker = name
            changed = true
        }
        if changed {
            var builder = TurnBuilder()
            builder.rebuild(utterances)
            turns = builder.turns
            if var engine = signalEngine {
                engine.invalidateTurnCache()
                signalEngine = engine
            }
        }
        // Keep the rename eligible for later diarization refinements.
        for (channel, labels) in channelLabels where labels.contains(label) {
            channelLabels[channel]?.insert(name)
        }
        // Keep the explicit base rename for provenance and, in a confirmed
        // one-on-one, display aliases. Unknown remote speech stays raw.
        if label == "Them" || label == "Meeting" {
            baseLabelRenames[label] = name
        }
        baseLabelRenames = baseLabelRenames.mapValues { $0 == label ? name : $0 }
        // Chain: A→B then B→C must leave A mapping to C.
        segmentRenames = segmentRenames.mapValues { $0 == label ? name : $0 }
        segmentRenames[label] = name
        // A bare label, or a name given to a single row, is not a voice the
        // diarizer knows. The name waits in `unboundNames` until a pass
        // attributes those rows to an unnamed voice, which is then renamed
        // through here and saves the profile. Telling the diarizer "Them"
        // directly meant slot 0, whoever that was.
        let waiting = unboundNames.removeValue(forKey: label) ?? Self.baseChannel(label)
        if let waiting, !nameIsVoice {
            unboundNames[name] = waiting
        } else {
            // A voice carries this name now; nothing is left to bind.
            unboundNames[name] = nil
        }

        // Live timeline + voice profile. The manager survives stopLive()
        // precisely so a post-session rename can still reach the clips.
        if waiting == nil {
            (captureManager ?? endedCaptureManager)?.renameSpeaker(label, to: name)
        }

        // The name is remembered the moment it's given — a too-short voice
        // clip must not lose the person from participant memory. Demo
        // renames leave no trace, like everything else about the demo.
        if !isDemo {
            ParticipantStore.remember(name: name)
            UserDefaults.standard.set(true, forKey: "hasSeenSpeakerNamingHint")
        }
        latestRemoteLabels = Set(latestRemoteLabels.map { $0 == label ? name : $0 })
        latestSystemSegments = latestSystemSegments.map {
            $0.speaker == label ? SpeakerSegment(speaker: name, start: $0.start, end: $0.end) : $0
        }
        recomputeRemoteAlias()
        // A rename can itself surface the pair ("Them 1" → "anna" while
        // "Anna Jones" owns other turns).
        maybeSuggestMerge()
        // Renaming from the post-session view: the file on disk still says
        // the old label — rewrite it or the name is gone on reopen.
        if !isLive {
            rewriteSavedTranscript(renamed: shown, to: name)
        }

        speakerNameSuggestions.removeAll { $0.label == label }
        mclog("[VM] Renamed speaker \(label) → \(name)")
    }

    /// Rename from a transcript row. A diarized or named label is a voice,
    /// and renames everywhere. A bare "Them"/"Meeting" row on a channel
    /// that already has diarized voices is speech not matched to anyone
    /// yet: every such row shares the label, whoever spoke, so only this
    /// row takes the name (see `unboundNames` for how its voice follows).
    func renameSpeaker(in turn: Turn, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespaces)
        // The row may have been attributed while the popover was open: read
        // its label now, so the name lands on the voice it turned into.
        let start = utterances.firstIndex { $0.id == turn.id }
        let label = start.map { utterances[$0].speaker } ?? turn.speaker
        guard isUnmatchedSpeech(label), let channel = Self.baseChannel(label) else {
            renameSpeaker(label, to: name)
            return
        }
        guard !name.isEmpty, name != label else { return }

        // The row's own utterances: the run starting at its first one.
        var rows: [Int] = []
        if var i = start {
            while i < utterances.count, utterances[i].speaker == label,
                  utterances[i].endT <= turn.endT {
                rows.append(i)
                i += 1
            }
        } else {
            rows = utterances.indices.filter {
                utterances[$0].speaker == label
                    && utterances[$0].t >= turn.t && utterances[$0].endT <= turn.endT
            }
        }
        guard let first = rows.first else { return }
        let shown = displaySpeaker(label)
        let stamp = utterances[first].formattedTime
        for i in rows {
            utterances[i].speaker = name
            userLabeledRows.insert(utterances[i].id)
        }
        var builder = TurnBuilder()
        builder.rebuild(utterances)
        turns = builder.turns
        if var engine = signalEngine {
            engine.invalidateTurnCache()
            signalEngine = engine
        }
        // A name some voice already carries is that person's label and
        // needs no voice of its own.
        if !channelLabels.values.contains(where: { $0.contains(name) }) {
            unboundNames[name] = channel
        }
        if !isDemo {
            ParticipantStore.remember(name: name)
            UserDefaults.standard.set(true, forKey: "hasSeenSpeakerNamingHint")
        }
        recomputeRemoteAlias()
        if !isLive {
            rewriteSavedTranscript(renamed: shown, to: name, atStamp: stamp)
        }
        mclog("[VM] Named one \(label) row \(name)")
    }

    /// The channel whose undiarized speech carries this bare label.
    private static func baseChannel(_ label: String) -> DiarizationChannel? {
        switch label {
        case "Them": return .system
        case "Meeting": return .mic
        default: return nil
        }
    }

    /// A bare base label on a channel whose diarizer has published voices.
    /// Naming such a row names that row only.
    func isUnmatchedSpeech(_ label: String) -> Bool {
        guard let channel = Self.baseChannel(label) else { return false }
        return !(channelLabels[channel] ?? []).isEmpty
    }

    func startVisualSpeakerAssistance(window: SpeakerWindowChoice) {
        guard isLive, !isDemo, !micOnly, let sessionStartDate else { return }
        speakerNameSuggestions.removeAll { $0.kind == .visualName }
        visualSpeakerCapture.start(window: window, sessionStart: sessionStartDate) { [weak self] in
            self?.refreshVisualSpeakerSuggestions()
        }
    }

    func stopVisualSpeakerAssistance() {
        visualSpeakerCapture.stop()
        speakerNameSuggestions.removeAll { $0.kind == .visualName }
    }

    private func refreshVisualSpeakerSuggestions() {
        guard isLive, !isDemo, !micOnly else { return }
        // Rebuild rather than keeping a stale match after diarization refines.
        speakerNameSuggestions.removeAll { $0.kind == .visualName }
        // With automatic snapshots on, a name that passes the evidence rules
        // is applied: the user asked for names to be picked up, and a card to
        // confirm each one is not that. A wrong one is one click to rename.
        let automatic = UserDefaults.standard.bool(forKey: VisualSpeakerCapture.automaticDefaultsKey)
        for match in visualNameMatches(observations: visualSpeakerCapture.observations,
                                       rosters: visualSpeakerCapture.rosters) {
            guard !speakerNameSuggestions.contains(where: { $0.label == match.label }),
                  segmentRenames[match.label] == nil else { continue }
            let suggestion = SpeakerNameSuggestion(label: match.label, name: match.name,
                                                   confidence: 0.8, kind: .visualName)
            guard !rejectedNameSuggestions.contains(suggestion.key) else { continue }
            // Only a name tied to a voice by timing. The one-on-one roster
            // says who is present, not who is talking, and a second voice
            // can still turn up: that one stays a suggestion.
            if automatic && match.timed {
                mclog("[VM] Speaker snapshots name \(match.label) as \(match.name)")
                renameSpeaker(match.label, to: match.name)
            } else {
                speakerNameSuggestions.append(suggestion)
            }
        }
    }

    /// Unnamed remote voices the snapshots can name: a highlighted tile's
    /// name seen twice while only that voice was talking, or (one-on-one)
    /// the single other name on screen. Names someone already carries are
    /// left out.
    private func visualNameMatches(observations: [VisualSpeakerObservation],
                                   rosters: [VisualRosterObservation])
        -> [(label: String, name: String, timed: Bool)] {
        var matches = VisualSpeakerEvidence.matches(observations,
                                                    segments: latestSystemSegments,
                                                    localSpeech: utterances)
            .map { (label: $0.label, name: $0.name, timed: true) }
        // Timing-aligned highlight evidence outranks the one-on-one roster.
        let owned = channelLabels[.system] ?? []
        // Bare "Them" is not a voice: it is speech the diarizer has not
        // labelled yet, so it neither counts as the one voice nor vetoes.
        let remote = latestRemoteLabels.union(utterances.lazy.map(\.speaker).filter {
            $0.hasPrefix("Them ") || owned.contains($0) || self.baseLabelRenames["Them"] == $0
        }).subtracting(["Them"])
        if let roster = VisualSpeakerEvidence.rosterMatch(rosters, remoteLabels: remote,
                                                          remoteSegments: latestSystemSegments),
           !matches.contains(where: { $0.label == roster.label }) {
            matches.append((label: roster.label, name: roster.name, timed: false))
        }
        let taken = Array(Set(utterances.map(\.speaker))) + [remoteAlias].compactMap { $0 }
        return matches.filter { match in
            !taken.contains(where: { VoiceProfileStore.samePerson($0, match.name) })
        }
    }

    // MARK: - One-on-one remote alias (display layer)

    /// The label a speaker should DISPLAY as. Aliases "Them"-family labels
    /// to the sole remote participant's name in a dual-channel one-on-one;
    /// everything else passes through. Stored labels stay raw — turns,
    /// partials, and saved-file serialization all resolve through here so
    /// the whole surface agrees.
    func displaySpeaker(_ label: String) -> String {
        guard let alias = remoteAlias,
              label == "Them" || label.hasPrefix("Them ") else { return label }
        return alias
    }

    /// Only a confirmed one-on-one may name unassigned speech. Observing
    /// one voice (even one the user named) does not prove other guests are
    /// absent. Either audio or transcript evidence of a second voice vetoes
    /// the alias; specifically named turns keep their own labels throughout.
    private func recomputeRemoteAlias() {
        guard preCallRemoteName != nil else {
            remoteAlias = nil
            return
        }
        let owned = channelLabels[.system] ?? []
        let transcriptLabels = Set(utterances.lazy.compactMap { utterance -> String? in
            let label = utterance.speaker
            guard label != "Them",
                  label.hasPrefix("Them ") || owned.contains(label)
                    || self.baseLabelRenames["Them"] == label else { return nil }
            return label
        })
        let evidence = transcriptLabels.isEmpty ? latestRemoteLabels : transcriptLabels

        if evidence.count >= 2 || latestRemoteLabels.count >= 2 {
            remoteAlias = nil
        } else if let only = evidence.first,
                  only != "Them", !only.hasPrefix("Them ") {
            remoteAlias = only
        } else if let renamed = baseLabelRenames["Them"] {
            remoteAlias = renamed
        } else {
            remoteAlias = preCallRemoteName
        }
    }

    /// Offer a one-tap merge when exactly two remote labels are probably
    /// one person: their names read as the same person ("anna" /
    /// "Anna Jones"), or the pre-call form said this call is a 1:1.
    /// Suggestion only, never auto-applied — confirming routes through
    /// renameSpeaker, so the transcript, live timeline, and voice profile
    /// all merge, and the one-on-one alias comes back on its own.
    ///
    /// Vetoed when the two labels' diarized speech overlaps in time: one
    /// voice cannot talk over itself, so real overlap means two people —
    /// this keeps the card away from an actual second guest the pre-call
    /// form didn't mention.
    private func maybeSuggestMerge() {
        guard !isDemo else { return }
        // Remote labels that own transcript words, in first-claim order.
        let owned = channelLabels[.system] ?? []
        var labels: [String] = []
        for u in utterances {
            let label = u.speaker
            guard label != "Them",
                  label.hasPrefix("Them ") || owned.contains(label)
                    || baseLabelRenames["Them"] == label,
                  !labels.contains(label) else { continue }
            labels.append(label)
        }
        guard labels.count == 2 else { return }

        func isSlot(_ s: String) -> Bool {
            s.wholeMatch(of: SpeakerNameInference.unnamedPattern) != nil
        }
        let samePair = VoiceProfileStore.samePerson(labels[0], labels[1])
        guard samePair || preCallRemoteName != nil else { return }

        // The surviving label must be a real name — merging INTO "Them 2"
        // would rename a slot to a slot label and save a profile under it.
        let survivor: String
        switch (isSlot(labels[0]), isSlot(labels[1])) {
        case (true, true): return
        case (false, true), (true, false):
            // Only the pre-call form can have brought us here (a slot label
            // never reads as the same person as a name), so the surviving
            // name must be the guest the form actually named — otherwise a
            // second real guest gets merged into the first, and confirming
            // would save their voice clip under someone else's profile.
            let named = isSlot(labels[0]) ? labels[1] : labels[0]
            guard let expected = preCallRemoteName,
                  VoiceProfileStore.samePerson(named, expected) else { return }
            survivor = named
        case (false, false):
            if let expected = preCallRemoteName,
               let match = labels.first(where: { VoiceProfileStore.samePerson($0, expected) }) {
                survivor = match
            } else if samePair {
                // The longer name carries more information ("Anna Jones"
                // over "anna").
                survivor = labels[0].count >= labels[1].count ? labels[0] : labels[1]
            } else {
                // Two full names, neither matching the expected guest —
                // no evidence which (if either) is right. Stay quiet.
                return
            }
        }
        let loser = labels[0] == survivor ? labels[1] : labels[0]

        let suggestion = SpeakerNameSuggestion(label: loser, name: survivor,
                                               confidence: 1, kind: .samePerson)
        guard !rejectedNameSuggestions.contains(suggestion.key),
              !speakerNameSuggestions.contains(where: { $0.key == suggestion.key }),
              !speechOverlaps(loser, survivor) else { return }
        speakerNameSuggestions.append(suggestion)
        mclog("[Names] Suggesting merge \(loser) → \(survivor)"
              + (samePair ? " (same-person names)" : " (expected 1:1)"))
    }

    /// Whether the two labels' segments in the latest system publish
    /// overlap by more than half a second in total.
    private func speechOverlaps(_ a: String, _ b: String) -> Bool {
        var total: TimeInterval = 0
        let aSegs = latestSystemSegments.filter { $0.speaker == a }
        for sb in latestSystemSegments where sb.speaker == b {
            for sa in aSegs {
                total += max(0, min(sa.end, sb.end) - max(sa.start, sb.start))
                if total > 0.5 { return true }
            }
        }
        return false
    }

    /// Post-session rename: atomically replace only the saved file's
    /// `## Transcript` section with freshly serialized turns. Title, notes,
    /// nudges, and any review the LLM already wrote stay byte-identical.
    private func rewriteSavedTranscript(renamed old: String, to name: String,
                                        atStamp: String? = nil) {
        guard let path = savedPath,
              let content = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        // Names were also changed on the meeting's saved page. The file is
        // then ahead of this session's memory, so apply this one rename to
        // it instead of writing the whole transcript over those changes.
        if MeetingNotesFile.speakerRenamedPaths.contains(URL(fileURLWithPath: path).standardizedFileURL.path) {
            let updated = MeetingNotesFile.renamingSpeaker(old, to: name, atStamp: atStamp, in: content)
            try? updated.write(toFile: path, atomically: true, encoding: .utf8)
            mclog("[VM] Renamed speaker in saved transcript: \(path)")
            return
        }
        rewriteSavedTranscript()
    }

    /// Write this session's transcript over the saved file's. Not when names
    /// were changed on the meeting's saved page: the file is then ahead of
    /// this session's memory.
    private func rewriteSavedTranscript() {
        guard let path = savedPath,
              !MeetingNotesFile.speakerRenamedPaths.contains(URL(fileURLWithPath: path).standardizedFileURL.path),
              let content = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        var lines = content.components(separatedBy: "\n")
        guard let heading = lines.firstIndex(of: "## Transcript") else { return }
        let body = lines.index(after: heading)
        let end = lines[body...].firstIndex { $0.hasPrefix("## ") } ?? lines.endIndex
        lines.replaceSubrange(body..<end, with: serializedTranscriptLines() + [""])
        try? lines.joined(separator: "\n")
            .write(toFile: path, atomically: true, encoding: .utf8)
        mclog("[VM] Rewrote saved transcript: \(path)")
    }

    /// The saved file's transcript body: coalesced turns with the display
    /// alias applied BEFORE coalescing, so "Them" and "Them 1" fragments of
    /// the same person merge into one line under their real name.
    private func serializedTranscriptLines() -> [String] {
        resolvedTurns().map { "- [\($0.formattedTime)] \($0.speaker): \($0.text)" }
    }

    /// Coalesced turns under display names. The saved file and the notes
    /// prompt both read these, so the first notes and a later Regenerate
    /// (which reads the file) see the same speakers.
    private func resolvedTurns() -> [Turn] {
        var builder = TurnBuilder()
        builder.rebuild(resolvedRows())
        return builder.turns
    }

    private func resolvedRows() -> [Utterance] {
        var resolved = utterances
        for i in resolved.indices {
            resolved[i].speaker = displaySpeaker(resolved[i].speaker)
        }
        return resolved
    }

    /// Accept an LLM name suggestion — routes through the full rename path.
    func confirmNameSuggestion(_ suggestion: SpeakerNameSuggestion) {
        renameSpeaker(suggestion.label, to: suggestion.name)
    }

    /// "Fix a misheard term" from a transcript row: persist the correction
    /// into the custom vocabulary (every future session repairs it), rewrite
    /// the current transcript in place so the fix lands instantly, and hand
    /// the running capture pipeline the updated normalizer so the rest of
    /// THIS call comes out right too.
    func fixMisheardTerm(wrote rawWrote: String, canonical rawCanonical: String) {
        let wrote = rawWrote.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\n", with: " ")
        // "=" is the vocabulary line separator — it can't appear in a term.
        let canonical = rawCanonical.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "=", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !wrote.isEmpty, !canonical.isEmpty, wrote.lowercased() != canonical.lowercased()
        else { return }

        let key = "customVocabularyText"
        let existing = UserDefaults.standard.string(forKey: key) ?? ""
        let line = "\(canonical) = \(wrote)"
        UserDefaults.standard.set(existing.isEmpty ? line : existing + "\n" + line, forKey: key)

        let foldVietnamese = sessionLanguage?.shouldFoldVietnameseArtifacts ?? true
        let fixer = VocabularyNormalizer(
            customText: line, foldVietnameseArtifacts: foldVietnamese)
        var changed = false
        for i in utterances.indices {
            let fixed = fixer.normalize(utterances[i].text)
            if fixed != utterances[i].text {
                utterances[i] = Utterance(t: utterances[i].t, speaker: utterances[i].speaker,
                                          text: fixed, endT: utterances[i].endT)
                changed = true
            }
        }
        if changed {
            var builder = TurnBuilder()
            builder.rebuild(utterances)
            turns = builder.turns
            // A fix inside a turn keeps the turn's id and can keep its
            // length; without this the corrected text would look unread.
            questionScan.checkedSize = [:]
            if var engine = signalEngine {
                engine.invalidateTurnCache()
                signalEngine = engine
            }
        }
        captureManager?.vocabulary = VocabularyNormalizer(
            customText: UserDefaults.standard.string(forKey: key) ?? "",
            foldVietnameseArtifacts: foldVietnamese)
        mclog("[VM] Vocabulary fix: \"\(wrote)\" → \"\(canonical)\" (rewrote \(changed ? "transcript" : "nothing"))")
    }

    func dismissNameSuggestion(_ suggestion: SpeakerNameSuggestion) {
        rejectedNameSuggestions.insert(suggestion.key)
        speakerNameSuggestions.removeAll { $0.key == suggestion.key }
    }

    /// Split an utterance across diarized speaker spans when at least two
    /// speakers each held a meaningful share of it. Words are allocated
    /// proportionally by span duration (the recognizer gives no word
    /// timestamps). Returns nil when the utterance is effectively
    /// single-speaker — the dominant-label path handles it.
    /// The segments that can overlap `u`: start ≥ u.t − longest segment
    /// (anything earlier must end before u starts) and start < u.endT.
    private static func overlapWindow(for u: Utterance, in segments: [SpeakerSegment],
                                      maxDur: TimeInterval) -> ArraySlice<SpeakerSegment> {
        func lowerBound(_ key: TimeInterval) -> Int {
            var lo = 0, hi = segments.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if segments[mid].start < key { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        return segments[lowerBound(u.t - maxDur)..<lowerBound(u.endT)]
    }

    private static func splitByDiarization(_ u: Utterance,
                                           segments: ArraySlice<SpeakerSegment>) -> [Utterance]? {
        guard u.duration > 1.5 else { return nil }
        // Overlapping spans in time order, merging near-adjacent same-speaker runs.
        var spans: [(speaker: String, start: TimeInterval, end: TimeInterval)] = []
        // Segments arrive sorted from SpeakerDiarizer.publish — re-sorting
        // here per utterance was O(n·m·log m) across a session for nothing.
        for seg in segments {
            let s = max(u.t, seg.start), e = min(u.endT, seg.end)
            guard e - s > 0.2 else { continue }
            if let last = spans.last, last.speaker == seg.speaker, s - last.end < 0.5 {
                spans[spans.count - 1].end = max(last.end, e)
            } else {
                spans.append((seg.speaker, s, e))
            }
        }
        let minPart = max(0.7, u.duration * 0.15)
        let strong = spans.filter { $0.end - $0.start >= minPart }
        guard Set(strong.map(\.speaker)).count >= 2 else { return nil }

        let words = u.text.split(separator: " ")
        guard words.count >= 4 else { return nil }
        let total = strong.reduce(0.0) { $0 + ($1.end - $1.start) }
        var parts: [Utterance] = []
        var idx = 0
        for (i, span) in strong.enumerated() {
            let isLast = i == strong.count - 1
            let share = (span.end - span.start) / total
            // The time share says roughly where the voice changes; the cut
            // itself goes to the nearest sentence end, so a line is not
            // handed to the next speaker halfway through.
            let take = isLast ? words.count - idx
                : TranscriptReconciler.snappedCut(
                    words: words,
                    target: idx + max(1, Int((Double(words.count) * share).rounded())),
                    lower: idx + 1) - idx
            guard take > 0 else { continue }
            let text = words[idx..<(idx + take)].joined(separator: " ")
            parts.append(Utterance(t: span.start, speaker: span.speaker,
                                   text: text, endT: span.end))
            idx += take
        }
        guard parts.count >= 2, idx >= words.count else { return nil }
        return parts
    }

    /// The speaker whose segments overlap this utterance the most.
    /// Requires meaningful overlap (>0.3s or >30% of the utterance).
    private static func dominantSpeaker(for u: Utterance, in segments: ArraySlice<SpeakerSegment>) -> String? {
        var overlapBySpeaker: [String: TimeInterval] = [:]
        for seg in segments {
            let overlap = min(u.endT, seg.end) - max(u.t, seg.start)
            if overlap > 0 {
                overlapBySpeaker[seg.speaker, default: 0] += overlap
            }
        }
        guard let best = overlapBySpeaker.max(by: { $0.value < $1.value }) else { return nil }
        let needed = min(0.3, max(0.1, u.duration * 0.3))
        return best.value >= needed ? best.key : nil
    }

    // MARK: - Meeting language

    /// Switch the running meeting's language (live header), and remember the
    /// choice for the next meeting like every other language control.
    /// Instant within one model; a model swap shows `languageSwitch` while
    /// the pipelines hold their audio.
    func switchLanguage(to selection: MeetingLanguageSelection, settings: SettingsViewModel?) {
        if let settings {
            settings.meetingLanguage = selection
        } else {
            UserDefaults.standard.set(selection.rawValue, forKey: MeetingLanguageSelection.defaultsKey)
            MeetingLanguageSelection.noteUsed(selection.resolved().language)
        }
        let target = selection.resolved()
        guard isLive, !isDemo, !isSwitchingLanguage, captureStartTask == nil,
              let manager = captureManager,
              target.language != sessionLanguage?.language else { return }
        isSwitchingLanguage = true
        let sessionID = currentSessionID
        let name = target.isAuto ? "multi-language" : target.englishName
        Task { [weak self] in
            do {
                try await manager.switchLanguage(to: target) { phase in
                    guard let self, self.currentSessionID == sessionID else { return }
                    switch phase {
                    case .downloading: self.languageSwitch = .downloading(name)
                    case .loading: self.languageSwitch = .loading(name)
                    }
                }
                guard let self, self.currentSessionID == sessionID, self.isLive else { return }
                self.adoptSessionLanguage(target)
            } catch {
                guard let self, self.currentSessionID == sessionID else { return }
                self.error = error.localizedDescription
                mclog("[VM] Language switch to \(target.code) failed: \(error.localizedDescription)")
            }
            guard let self, self.currentSessionID == sessionID else { return }
            self.languageSwitch = nil
            self.isSwitchingLanguage = false
        }
    }

    private func adoptSessionLanguage(_ target: ResolvedMeetingLanguage) {
        sessionLanguage = target
        sessionLanguageSwitched = true
        if usedFallbackEngine, captureManager?.transcriptionEngine.isParakeet == true {
            leftFallbackEngine = true
        }
        if !target.isEnglish, var engine = signalEngine {
            engine.restrictToMultilingualSafe()
            signalEngine = engine
        }
        captureManager?.vocabulary = VocabularyNormalizer(
            customText: UserDefaults.standard.string(forKey: "customVocabularyText") ?? "",
            foldVietnameseArtifacts: target.shouldFoldVietnameseArtifacts)
        mclog("[VM] Meeting language now \(target.code) (\(captureManager?.engineLabel ?? "?"))")
    }

    /// The single language this meeting was held in, when there was one.
    /// Auto and switched meetings have none; their notes follow detection.
    private var singleSessionLanguage: MeetingLanguageSelection? {
        guard let sessionLanguage, !sessionLanguageSwitched, !sessionLanguage.isAuto else { return nil }
        return sessionLanguage.language
    }

    /// Insert keeping chronological order — the You and Them pipelines emit
    /// independently, so arrivals can be slightly out of order.
    private func insertUtterance(_ u: Utterance) {
        if elapsedTime - u.endT < 3 {
            overlaySpeaker = u.speaker
            overlaySpeechAt = Date()
        }
        var u = u
        // Remote names are a reversible display alias until diarization
        // identifies the voice. A bare "Them" rename must not permanently
        // claim the words of another guest arriving later.
        if u.speaker != "Them", let mapped = baseLabelRenames[u.speaker] {
            u.speaker = mapped
        }
        languageTally.add(u.text)
        if let last = utterances.last, u.t < last.t {
            let idx = utterances.lastIndex(where: { $0.t <= u.t })
                .map { utterances.index(after: $0) } ?? 0
            utterances.insert(u, at: idx)
        } else {
            utterances.append(u)
        }
        if !visualSpeakerCapture.observations.isEmpty || !visualSpeakerCapture.rosters.isEmpty {
            refreshVisualSpeakerSuggestions()
        }
    }

    // MARK: - Feedback

    func recordFeedback(nudgeId: UUID, feedback: NudgeFeedback) {
        if let i = nudges.firstIndex(where: { $0.id == nudgeId }) {
            nudges[i].feedback = feedback
            // Explicit feedback (overlay or post-hoc feed buttons)
            // overrides an earlier machine-observed ignore.
            nudges[i].wasIgnored = nil
        }
        backoff.userInteracted()
        if activeNudge?.id == nudgeId {
            dismissActiveNudge()
        }
        // Also update in engine's allNudges
        if var engine = signalEngine {
            engine.recordFeedback(nudgeId: nudgeId, feedback: feedback)
            signalEngine = engine
        }
    }

    // MARK: - Post-call review

    private func reviewTranscript() -> String {
        resolvedTurns().map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
    }

    func generateReview(ollamaManager: OllamaManager, settings: SettingsViewModel,
                        speakerPass: Task<Void, Never>? = nil,
                        finalWords: Task<Void, Never>? = nil) {
        guard !isGeneratingSummary else { return }
        guard !utterances.isEmpty else {
            // An empty session still holds whatever it pinned.
            let ended = sessionModelState
            sessionModelState = nil
            Task { [weak self] in await self?.releaseSessionModel(ended) }
            return
        }
        isGeneratingSummary = true
        meetingReview = nil
        reviewAIError = nil

        let durationMin = max(1, Int(elapsedTime) / 60)

        // Demo sessions never reach the LLM: reviewing a scripted meeting as
        // if it were real would be the user's first review experience.
        // Mock mode also stays deterministic.
        if isDemo || settings.useMock {
            if let speakerPass {
                let token = sessionToken
                Task {
                    await speakerPass.value
                    guard token == sessionToken else { return }
                    isGeneratingSummary = false
                    generateReview(ollamaManager: ollamaManager, settings: settings)
                }
                return
            }
            let ended = sessionModelState
            sessionModelState = nil
            finishReview(instantReview(durationMinutes: durationMin))
            Task { [weak self] in await self?.releaseSessionModel(ended) }
            return
        }

        // Post-call notes are independent of live coaching. Capture is stopped,
        // so a coaching-off/basic-mode meeting can now prepare AI just like the
        // saved meeting's Regenerate action. Keep an existing pinned provider.
        let pinnedModel = sessionModelState?.pinnedModel
        let generationID = UUID()
        reviewGenerationID = generationID

        let reviewNudges = nudges
        let reviewContext = self.reviewContext
        // The file these notes belong to. If the next meeting starts while
        // they are being written, they still go there (see NotesBackfill).
        let notesPath = savedPath
        let reviewLanguage = (settings.notesLanguage).notesLanguageName(
            meetingLanguage: singleSessionLanguage,
            detected: languageTally.dominant)

        Task {
            // Draft from the complete transcript, not one missing its end.
            await finalWords?.value
            var summary: String?
            let ready: Bool
            if let pinnedModel {
                if AIConfiguration.cloud(from: pinnedModel) != nil {
                    ready = true
                } else {
                    ready = await ollamaManager.ensureRunning()
                }
            } else {
                ready = await settings.prepareAI(ollamaManager: ollamaManager)
            }
            guard reviewGenerationID == generationID else {
                handOffNotes(path: notesPath, summary: nil)
                return
            }
            let reviewModel = pinnedModel ?? settings.effectiveModel
            @MainActor func draft(from transcript: String) async throws -> String {
                let (system, user) = PromptBuilder.buildPostCallReviewPrompt(
                    nudges: reviewNudges, transcript: transcript, context: reviewContext,
                    durationMinutes: durationMin, languageName: reviewLanguage,
                    budget: ReviewBudget.forModel(reviewModel))
                return try await Self.completeReview(reviewModel, system, user)
            }

            // Read after model startup: the speaker pass may already have
            // finished. Compare displayed turns, not raw diarizer clusters.
            var source = reviewTranscript()
            do {
                if ready {
                    if pinnedModel == nil {
                        sessionModelState = .pinned(sessionModelState?.sessionID ?? UUID(), reviewModel)
                    }
                    summary = try await draft(from: source)
                }
                if let speakerPass, reviewGenerationID == generationID {
                    if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       source == reviewTranscript() {
                        // Read-only preview. Never persist or share this draft.
                        meetingReview = MeetingReview.parse(llmText: summary, talkShare: talkStats.sessionShare)
                    }
                    await speakerPass.value
                    if reviewGenerationID == generationID {
                        meetingReview = nil
                        let verified = reviewTranscript()
                        if ready && source != verified {
                            source = verified
                            summary = nil
                            summary = try await draft(from: source)
                        }
                    }
                }
            } catch {
                await speakerPass?.value
                guard reviewGenerationID == generationID else {
                    handOffNotes(path: notesPath, summary: nil)
                    return
                }
                if !ClaudeAccount.isSetupProblem(error.localizedDescription), let notesPath {
                    NotesBackfill.enqueue(notesPath, justFailed: true)
                    scheduleNotesRetries()
                    reviewAIError = "\(error.localizedDescription) A basic recap is shown for now; MeetMouse will retry the AI notes automatically."
                } else {
                    reviewAIError = "\(error.localizedDescription) A basic recap is shown; retry from the saved meeting."
                }
                mclog("[Review] AI unavailable; using instant review")
            }
            guard reviewGenerationID == generationID else {
                // A new meeting took over. If the saved speakers changed,
                // hand off to the file-based retry instead of saving stale notes.
                if let notesPath, let content = try? String(contentsOfFile: notesPath, encoding: .utf8),
                   NotesBackfill.source(in: content)?.transcript != source {
                    summary = nil
                }
                handOffNotes(path: notesPath, summary: summary)
                return
            }
            if !ready {
                reviewAIError = settings.availableModels.isEmpty
                    ? "A basic recap is shown. Set up AI notes to get full summaries and follow-ups."
                    : "The local AI model couldn't start, so a basic recap is shown. Try Regenerate from the saved meeting, or restart MeetMouse."
            }
            if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finishReview(MeetingReview.parse(llmText: summary,
                                                 talkShare: talkStats.sessionShare))
                // These are the AI notes: nothing is left to retry.
                if let notesPath { NotesBackfill.resolve(notesPath) }
            } else {
                if reviewAIError == nil {
                    reviewAIError = "AI returned no notes. A basic recap is shown; retry from the saved meeting."
                }
                finishReview(instantReview(durationMinutes: durationMin))
            }
            // Release the post-call model, including one loaded only for notes.
            // A new meeting invalidates this generation and owns its own model.
            let ended = sessionModelState
            sessionModelState = nil
            await releaseSessionModel(ended)
            // A meeting just ended and its model is free: earlier meetings
            // still waiting for AI notes get theirs now.
            runNotesBackfill()
        }
    }

    /// The session moved on to another meeting while this one's notes were
    /// being written. Finished notes are saved to its file; unfinished ones
    /// are queued and written from the file.
    private func handOffNotes(path: String?, summary: String?) {
        guard let path, FileManager.default.fileExists(atPath: path) else { return }
        if let summary, NotesBackfill.save(summary, toPath: path) {
            mclog("[Review] Notes finished after the next meeting started; saved to the file")
            return
        }
        NotesBackfill.enqueue(path)
        runNotesBackfill()
    }

    /// Single epilogue for every review path: publish, stop the spinner,
    /// and persist into the session file.
    private func finishReview(_ review: MeetingReview) {
        meetingReview = review
        isGeneratingSummary = false
        persistReview()
        // The review's title names the meeting from full understanding —
        // adopt it over the word-frequency heuristic (never over a human).
        if let title = review.title, let path = savedPath {
            TranscriptSearch.adoptGeneratedTitle(title, for: URL(fileURLWithPath: path))
        }
        // Team members share notes by default; TeamSpace listens for this.
        if let path = savedPath {
            NotificationCenter.default.post(name: Notification.Name("MeetMouse.meetingNotesReady"),
                                            object: nil, userInfo: ["path": path])
        }
    }

    /// Toggle one Suggested Next Step's checkbox and persist immediately —
    /// checked state survives restarts as "- [x]" task lines in the file.
    func toggleActionItem(_ id: UUID) {
        guard var review = meetingReview,
              let i = review.actionItems.firstIndex(where: { $0.id == id }) else { return }
        review.actionItems[i].isDone.toggle()
        meetingReview = review
        persistReview()
    }

    /// Write the review into the saved session file under "## Review" so
    /// trends and the rubric advisor can mine it later. Replaces any earlier
    /// review section — reviews can be regenerated (and checkbox toggles
    /// re-persist through the same path).
    private func persistReview() {
        guard let path = savedPath, let review = meetingReview,
              var content = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        if let range = content.range(of: "\n## Review") {
            content = String(content[..<range.lowerBound])
        }
        content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        content += "\n\n## Review\n\n\(review.recapMarkdown)\n"
        try? content.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func instantReview(durationMinutes: Int) -> MeetingReview {
        DeterministicReview.review(nudges: nudges,
                                   utterances: utterances,
                                   context: reviewContext,
                                   durationMinutes: durationMinutes,
                                   talkShare: talkStats.sessionShare)
    }

    // MARK: - Nudge quotes

    /// The transcript moment behind a nudge: the turn active at the nudge's
    /// call-relative timestamp plus the following turn (the exchange).
    /// Pure lookup — works retroactively on nudges from any session.
    func turnsAround(_ timestamp: TimeInterval) -> [Turn] {
        guard !turns.isEmpty else { return [] }
        guard let idx = turns.lastIndex(where: { $0.t <= timestamp }) else {
            return [resolvedForDisplay(turns[0])]
        }
        var result = [resolvedForDisplay(turns[idx])]
        if idx + 1 < turns.count { result.append(resolvedForDisplay(turns[idx + 1])) }
        return result
    }

    /// A copy of the turn carrying its display label — nudge quotes must
    /// agree with the transcript pane's aliased names.
    private func resolvedForDisplay(_ turn: Turn) -> Turn {
        let name = displaySpeaker(turn.speaker)
        guard name != turn.speaker else { return turn }
        return Turn(id: turn.id, speaker: name, isYou: turn.isYou,
                    t: turn.t, endT: turn.endT, text: turn.text,
                    wordCount: turn.wordCount, utteranceCount: turn.utteranceCount)
    }

    // MARK: - Planned questions

    /// Mark planned questions as covered when a "You" turn contains most of
    /// the question's content words. Keyword overlap, not exact match — the
    /// spoken phrasing never matches the typed one.
    /// Manual override from the live checklist: tapping a row toggles it.
    func togglePlannedQuestion(_ index: Int) {
        if askedPlannedQuestions.contains(index) {
            askedPlannedQuestions.remove(index)
            manuallyUncheckedQuestions.insert(index)
        } else {
            askedPlannedQuestions.insert(index)
            manuallyUncheckedQuestions.remove(index)
        }
    }

    private func updatePlannedQuestionCoverage() {
        let questions = preCallContext.plannedQuestions
        guard !questions.isEmpty else { return }
        // A changed question list starts over: every turn is new to it.
        if questions != questionScan.questions {
            questionScan = QuestionScan(questions: questions,
                                        keywords: questions.map(Self.questionKeywords))
        }
        let pending = questions.indices.filter {
            !askedPlannedQuestions.contains($0) && !manuallyUncheckedQuestions.contains($0)
                && !questionScan.keywords[$0].isEmpty
        }
        guard !pending.isEmpty else { return }
        // This runs on every utterance and every few seconds. Only turns
        // that are new or have grown since the last pass are tokenized —
        // an unasked question used to re-read the whole meeting each time.
        for turn in turns where turn.isYou {
            let size = turn.text.utf8.count
            guard questionScan.checkedSize[turn.id] != size else { continue }
            questionScan.checkedSize[turn.id] = size
            let turnWords = Set(TextAnalysis.words(turn.text))
            for i in pending where !askedPlannedQuestions.contains(i) {
                let keywords = questionScan.keywords[i]
                let matched = keywords.filter(turnWords.contains).count
                // ≥60% of content words (and at least one) heard in one turn.
                if matched > 0, matched * 10 >= keywords.count * 6 {
                    askedPlannedQuestions.insert(i)
                    mclog("[Questions] Covered planned question #\(i + 1)")
                }
            }
        }
    }

    /// Content words of a planned question — question scaffolding and
    /// filler stripped so matching keys on the substance.
    static func questionKeywords(_ question: String) -> [String] {
        let stop: Set<String> = [
            "what", "how", "why", "when", "where", "who", "which", "whose",
            "the", "a", "an", "is", "are", "was", "were", "do", "does", "did",
            "you", "your", "yours", "we", "our", "ours", "they", "their",
            "to", "of", "in", "on", "for", "about", "and", "or", "if",
            "it", "its", "that", "this", "these", "those", "there",
            "have", "has", "had", "be", "been", "being", "will", "would",
            "could", "should", "can", "with", "them", "us", "i", "my", "me",
            "get", "got", "any", "some", "at", "as", "by", "from", "up",
        ]
        return TextAnalysis.words(question).filter { $0.count >= 3 && !stop.contains($0) }
    }

    // MARK: - Semantic heartbeat (tier 2)

    private func startSemanticHeartbeat(ollamaManager: OllamaManager, settings: SettingsViewModel) {
        semanticTask = Task { @MainActor [weak self] in
            // Let the meeting build some context before the first pass.
            try? await Task.sleep(for: .seconds(90))

            // Each pass is a full local-LLM prompt eval — the single biggest
            // recurring CPU cost of a session. Two gates keep it honest
            // (field data 2026-08-06: 62 passes over a 72-min call, every
            // one returning zero calls):
            //   - skip when fewer than 3 utterances arrived since the last
            //     pass — the window the model would see barely changed;
            //   - after each empty pass stretch the interval one step
            //     (60→90→120s); any fired nudge snaps it back to 60. A
            //     nudge-worthy moment stays in the 180s window, so the
            //     worst-case extra latency is one stretched beat.
            var analyzedCount = 0
            var interval = SemanticCoach.heartbeatSeconds
            while !Task.isCancelled, let self, self.isLive {
                guard settings.semanticCoachEnabled else {
                    self.shedSessionModel(settings: nil)
                    break
                }
                let cloud = self.sessionModelState?.pinnedModel.flatMap(AIConfiguration.cloud(from:)) != nil
                if cloud || ollamaManager.status == .running, let coach = self.semanticCoach,
                   self.utterances.count - analyzedCount >= 3 {
                    analyzedCount = self.utterances.count
                    let newNudges = await coach.analyze(
                        utterances: self.utterances,
                        elapsed: self.elapsedTime,
                        context: self.sessionContext
                    )
                    guard self.isLive, !Task.isCancelled else { break }
                    if cloud {
                        if let error = coach.lastError {
                            self.basicModeNotice = .init(cause: "Cloud AI unavailable",
                                                        detail: "\(error) Transcription and built-in coaching continue.")
                        } else {
                            self.basicModeNotice = nil
                        }
                    }
                    interval = newNudges.isEmpty
                        ? min(interval + 30, 120)
                        : SemanticCoach.heartbeatSeconds
                    for nudge in newNudges {
                        self.nudges.append(nudge)
                        self.setActiveNudge(nudge)
                        mclog("[Semantic] \(nudge.type.rawValue): \(nudge.text)")
                    }
                }
                if cloud || ollamaManager.status == .running, let inference = self.nameInference {
                    // Piggybacks the heartbeat; throttles itself and skips
                    // entirely when every speaker is already named.
                    let suggestions = await inference.analyze(
                        utterances: self.utterances,
                        elapsed: self.elapsedTime,
                        rejected: self.rejectedNameSuggestions
                    )
                    guard self.isLive else { break }
                    for s in suggestions
                    where !self.speakerNameSuggestions.contains(where: { $0.label == s.label }) {
                        self.speakerNameSuggestions.append(s)
                        mclog("[Names] Suggesting \(s.label) = \(s.name) (\(s.confidence))")
                    }
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    // MARK: - Signal tick

    private func startSignalTick() {
        signalTickTask = Task { @MainActor [weak self] in
            // Wait for some transcript to accumulate
            try? await Task.sleep(for: .seconds(5))

            while !Task.isCancelled, let self, self.isLive {
                self.runSignalEvaluation()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func runSignalEvaluation() {
        guard var engine = signalEngine, !utterances.isEmpty else { return }

        let rawPending = isLive && !isDemo && !micOnly &&
            (captureManager?.remoteSpeechPending == true ||
             (livePartials["Them"] != nil && Date().timeIntervalSince(lastRemotePartial) < 10))
        let now = Date()
        if rawPending { remotePendingSince = remotePendingSince ?? now } else { remotePendingSince = nil }
        let remotePending = rawPending && now.timeIntervalSince(remotePendingSince ?? now) < 10
        let newNudges = engine.evaluate(
            utterances: utterances,
            elapsed: elapsedTime,
            context: sessionContext,
            remoteSpeechPending: remotePending
        )
        turns = engine.turns
        signalEngine = engine
        talkStats.update(turns: turns, elapsed: elapsedTime)
        updatePlannedQuestionCoverage()

        for nudge in newNudges {
            nudges.append(nudge)
            setActiveNudge(nudge)
            mclog("[Signal] \(nudge.type.rawValue): \(nudge.text)")
        }

        if newNudges.isEmpty && activeNudge == nil {
            status = "Listening — \(utterances.count) utterances"
        }
    }

    private func setActiveNudge(_ nudge: Nudge) {
        // Overlay contention: a nudge for the user's focus goal is not
        // replaced by an off-focus one of equal or lower urgency — it still
        // lands in the feed. High-stakes corrections always break through.
        if let current = activeNudge,
           focusTypes.contains(current.type), !focusTypes.contains(nudge.type),
           Self.urgencyRank(nudge.urgency) <= Self.urgencyRank(current.urgency) {
            return
        }
        // Fatigue backoff: after consecutive ignored nudges the overlay
        // goes quiet for a growing gap — the nudge stays feed-only.
        guard backoff.shouldDisplay(urgency: nudge.urgency,
                                    isPositive: nudge.type.isPositive,
                                    isFocusType: focusTypes.contains(nudge.type),
                                    now: elapsedTime) else {
            return
        }
        activeNudge = nudge
        // Auto-dismiss: positives ("green") hold a little longer — praise is
        // the easiest thing to miss while looking at a face on another screen.
        let displaySeconds: Double = nudge.type.isPositive ? 10 : 6
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(displaySeconds))
            guard let self, self.activeNudge?.id == nudge.id else { return }
            // Held the overlay for the full window, untouched — that's an
            // ignore. Displaced nudges never reach here (the id guard).
            if let i = self.nudges.firstIndex(where: { $0.id == nudge.id }),
               self.nudges[i].feedback == nil {
                self.nudges[i].wasIgnored = true
                self.backoff.nudgeIgnored()
            }
            self.dismissActiveNudge()
        }
    }

    private static func urgencyRank(_ urgency: NudgeUrgency) -> Int {
        switch urgency {
        case .low: return 0
        case .med: return 1
        case .high: return 2
        }
    }

    private func dismissActiveNudge() {
        withAnimation(.easeOut(duration: 0.3)) {
            activeNudge = nil
        }
        dismissTask?.cancel()
        dismissTask = nil
    }

    // MARK: - Timer & silence

    private func startTimer(from start: Date) {
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.isLive {
                self.elapsedTime = Date().timeIntervalSince(start)
                if self.elapsedTime - self.lastCheckpointAt >= 30 { self.checkpointSession() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func startSilenceCheck() {
        silenceCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))

            while !Task.isCancelled, let self, self.isLive {
                let lastUtteranceTime = self.utterances.last?.t ?? 0
                let silenceDuration = self.elapsedTime - lastUtteranceTime

                if silenceDuration >= self.silenceThreshold && !self.showSilenceWarning {
                    // Two very different diagnoses share this trigger. A
                    // transcript that flowed and stopped = the room went
                    // quiet ("Meeting ended?"). A transcript that never
                    // really started = WE can't hear — typically a call
                    // whose audio lives on the iPhone or a headset (field
                    // report 2026-08-06: relayed call, "Listening", one
                    // utterance, then blamed the room). Blaming the room
                    // for a capture gap hides the one thing the user could
                    // actually fix.
                    self.silenceLooksLikeCaptureGap = self.utterances.count <= 3
                    self.showSilenceWarning = true
                    mclog("[Silence] No speech for \(Int(silenceDuration))s — showing \(self.silenceLooksLikeCaptureGap ? "capture-gap" : "meeting-ended") warning")
                } else if silenceDuration < self.silenceThreshold && self.showSilenceWarning {
                    self.showSilenceWarning = false
                    mclog("[Silence] Speech resumed — dismissed warning")
                }

                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func dismissSilenceWarning() {
        showSilenceWarning = false
    }

    // MARK: - Save session

    func checkpointSession() {
        guard isLive, !isDemo, let startedAt = sessionStartDate,
              !utterances.isEmpty || !livePartials.isEmpty else { return }
        lastCheckpointAt = elapsedTime
        var rows = resolvedRows()
        for (speaker, text) in livePartials where !text.trimmingCharacters(in: .whitespaces).isEmpty {
            var row = pendingRow(speaker, text)
            row.speaker = displaySpeaker(speaker)
            rows.append(row)
        }
        rows = TranscriptReconciler.sortedByTime(rows)
        guard !rows.isEmpty else { return }
        let title = meetingTitleProvider?() ?? Self.sessionTitle(context: sessionContext) ?? "Meeting"
        let draft = sessionDocument(startedAt: startedAt, title: "Recovered — " + title, rows: rows)
        let token = sessionToken
        do {
            if checkpoint == nil {
                checkpoint = try SessionCheckpoint(in: Self.recoveryDirectory, startedAt: startedAt)
            }
            checkpoint?.write(draft) { [weak self] in
                Task { @MainActor in
                    guard let self, self.isLive, self.sessionToken == token else { return }
                    self.error = "Couldn’t update the local meeting backup. Check available disk space."
                }
            }
        } catch {
            self.error = "Couldn’t start the local meeting backup. Check available disk space."
        }
    }

    private func sessionDocument(startedAt: Date, title: String?, rows: [Utterance]) -> SessionCheckpoint.Document {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        var lines: [String] = []
        lines.append("# MeetMouse Session — \(formatter.string(from: startedAt))")
        if let title {
            lines.append("**Title:** \(title)")
        }
        lines.append("**Duration:** \(elapsedFormatted)")
        lines.append("**Utterances:** \(rows.count)")
        lines.append("**Nudges:** \(nudges.count)")
        lines.append("**Engine:** \(captureManager?.engineLabel ?? sessionEngineLabel ?? "unknown")")
        if sessionLanguage != nil {
            lines.append("**Language:** \(singleSessionLanguage?.rawValue ?? MeetingLanguageSelection.auto.rawValue)")
        }
        if let share = talkStats.sessionShare {
            lines.append("**Talk ratio:** \(Int(share * 100))% you")
        }
        lines.append("")

        // Pre-call context
        // Confirmed guests are saved even without a goal: Regenerate reads
        // this section back (PreCallContext.saved) so notes keep who was there.
        if !preCallContext.meetingGoal.isEmpty || !sessionContext.participants.isEmpty {
            lines.append("## Pre-Call Context")
            if !preCallContext.meetingGoal.isEmpty {
                lines.append("**Goal:** \(preCallContext.meetingGoal)")
            }
            if preCallContext.scheduledDurationMinutes > 0 {
                lines.append("**Scheduled Duration:** \(preCallContext.scheduledDurationMinutes) min")
            }
            if !sessionContext.participants.isEmpty {
                lines.append("**Participants:** \(sessionContext.participants.map { "\($0.name) (\($0.role))" }.joined(separator: ", "))")
            }
            if !preCallContext.myKnownTendencies.isEmpty {
                lines.append("**Known Tendencies:** \(preCallContext.myKnownTendencies.joined(separator: ", "))")
            }
            lines.append("")
        }

        // Planned questions with coverage — checked = heard in a You turn.
        if !preCallContext.plannedQuestions.isEmpty {
            lines.append("## Planned Questions")
            for (i, q) in preCallContext.plannedQuestions.enumerated() {
                lines.append("- [\(askedPlannedQuestions.contains(i) ? "x" : " ")] \(q)")
            }
            lines.append("")
        }

        // Transcript — coalesced turns, not raw utterances. The far side
        // commits in small fragments ("Can you hear" / "me?") and a saved
        // file full of 1-3 word lines is unreadable next to any other
        // tool's export. Turns keep one timestamp per thought; the pane
        // renders the same shape.
        lines.append("## Transcript")
        let header = lines
        lines = [""]

        // Nudges
        if !nudges.isEmpty {
            lines.append("## Nudges")
            for n in nudges {
                // Mutually exclusive suffixes: explicit feedback wins over
                // the machine-observed ignore marker.
                let feedbackStr = n.feedback.map { " | feedback: \($0.rawValue)" }
                    ?? (n.wasIgnored == true ? " | ignored" : "")
                lines.append("- [\(n.formattedTime)] **\(n.typeKey)** (\(n.urgency.rawValue)): \(n.text)\(feedbackStr)")
            }
            lines.append("")
        }

        return SessionCheckpoint.Document(header: header, rows: rows, footer: lines)
    }

    private func discardCheckpoint() {
        do {
            try checkpoint?.discard()
            checkpoint = nil
        } catch {
            mclog("[Recovery] Could not remove draft: \(error.localizedDescription)")
        }
    }

    private func saveSession() {
        guard !utterances.isEmpty else {
            discardCheckpoint()
            return
        }

        let dir = AppSupport.sessionsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Title precedence: the real meeting name (from the meeting's
        // window title, via detection) beats the pre-call-derived
        // "person · subject", which beats nothing (the sidebar's transcript
        // heuristic fills that in later). The filename leads with the date
        // — it's the sort key and is parsed for the session date — then
        // carries the slugified title and participants so external tools
        // can find a meeting by name.
        let startedAt = sessionStartDate ?? Date().addingTimeInterval(-elapsedTime)
        let title = meetingTitleProvider?() ?? Self.sessionTitle(context: sessionContext)
        let participants = sessionParticipants()
        let file = TranscriptStore.uniqueTranscriptFile(
            in: dir, date: startedAt, title: title, participants: participants)

        let content = sessionDocument(startedAt: startedAt, title: title, rows: resolvedRows()).markdown
        do {
            try content.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            do {
                let backup = try checkpoint ?? SessionCheckpoint(in: Self.recoveryDirectory, startedAt: startedAt)
                checkpoint = backup
                let recovered = sessionDocument(startedAt: startedAt, title: "Recovered — " + (title ?? "Meeting"),
                                                rows: resolvedRows())
                try backup.saveFallback(recovered)
                self.error = "Couldn’t save to the meetings folder. A local backup will be recovered at the next launch."
            } catch {
                self.error = "Couldn’t save the meeting or its backup. Copy the transcript before quitting."
            }
            return
        }
        discardCheckpoint()
        savedPath = file.path
        // Machine-readable twin: the .json sidecar + one index.jsonl line
        // that let external AI tools use the folder without parsing our
        // markdown header.
        TranscriptStore.record(
            TranscriptStore.Metadata(title: title, startedAt: startedAt,
                                     durationMin: elapsedTime / 60,
                                     participants: participants,
                                     source: "meetingcoach"),
            for: file)
        status = "Session saved to \(dir.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))/"
    }

    /// Who was in the meeting, for the filename and sidecar metadata:
    /// pre-call context names when the user filled them in, else the real
    /// (renamed/recognized) speaker names heard in the transcript. Generic
    /// labels ("You", "Them 2", "Speaker A") aren't participants.
    private func sessionParticipants() -> [String] {
        let fromContext = sessionContext.participants
            .map { $0.name.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !fromContext.isEmpty { return fromContext }
        var seen = Set<String>()
        var named: [String] = []
        for utterance in utterances {
            let speaker = displaySpeaker(utterance.speaker)
            guard seen.insert(speaker).inserted else { continue }
            let generic = speaker == "You" || speaker == "Them"
                || speaker == "Meeting" || speaker.hasPrefix("Them ")
                || speaker.hasPrefix("Speaker")
            if !generic { named.append(speaker) }
        }
        return named
    }

    /// "Chris · close the deal" from pre-call context (first named
    /// participant + goal); nil when there's no context to name it by.
    static func sessionTitle(context: PreCallContext) -> String? {
        let person = context.participants
            .map { $0.name.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        var subject = context.meetingGoal
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        if subject.count > 48 { subject = String(subject.prefix(45)) + "…" }
        let parts = [person, subject.isEmpty ? nil : subject].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
