import Accelerate
import AVFoundation
import FluidAudio
import Foundation

/// Shared Parakeet ASR engine (FluidAudio, on-device CoreML).
///
/// Benchmarked against SFSpeechRecognizer on identical 77s meeting audio:
/// Apple's on-device engine dropped the first 60 seconds and mangled domain
/// terms ("rev share" → "Risha"); Parakeet v2 was near-verbatim. One model
/// instance serves both pipelines; transcribe calls are actor-serialized.
actor ParakeetEngine {
    static let shared = ParakeetEngine()

    private var manager: AsrManager?
    private var loadedVersion: ModelKey?
    /// The latest load. Loads run one after another so the last request
    /// wins: a mid-call language switch still loading when its meeting ends
    /// must not finish after (and evict) the next meeting's model.
    private var loadChain: Task<Bool, Never>?

    private enum ModelKey: String, Sendable {
        case v2, v3
    }

    private nonisolated static func key(for version: AsrModelVersion) -> ModelKey? {
        switch version {
        case .v2: .v2
        case .v3: .v3
        default: nil
        }
    }

    /// True when the Parakeet model files are already on disk, so loading
    /// needs no network. Mirrors the exact check downloadAndLoad performs
    /// before deciding to fetch. Checked at session start so a fresh install
    /// is never blocked behind the ~600 MB download — it starts on the
    /// SFSpeech fallback instead while the model fetches in the background.
    nonisolated static func isCachedOnDisk(_ version: AsrModelVersion = .v2) -> Bool {
        guard PlatformSupport.neuralModelsSupported else { return false }
        return AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version)
    }

    /// Load the engine, downloading models on first run (~600 MB, cached in
    /// Application Support/FluidAudio). Returns false if unavailable — the
    /// caller falls back to SFSpeechRecognizer.
    func ensureLoaded(version: AsrModelVersion = .v2) async -> Bool {
        guard PlatformSupport.neuralModelsSupported else {
            mclog("[Parakeet] Skipped — model crashes on Intel (see PlatformSupport)")
            return false
        }
        guard let requested = Self.key(for: version) else {
            mclog("[Parakeet] Unsupported model requested")
            return false
        }
        let previous = loadChain
        let load = Task {
            _ = await previous?.value
            return await self.load(requested, version: version)
        }
        loadChain = load
        return await load.value
    }

    private func load(_ requested: ModelKey, version: AsrModelVersion) async -> Bool {
        if manager != nil, loadedVersion == requested { return true }
        // The old manager can't serve this session anyway (transcribe gates on
        // loadedVersion), so release it before loading the other version rather
        // than peaking at two full model sets.
        if manager != nil {
            await manager?.cleanup()
            manager = nil
            loadedVersion = nil
        }
        do {
            let models = try await AsrModels.downloadAndLoad(version: version)
            let m = AsrManager(config: .default)
            try await m.loadModels(models)
            manager = m
            loadedVersion = requested
            mclog("[Parakeet] \(requested.rawValue) engine ready")
            return true
        } catch {
            mclog("[Parakeet] \(requested.rawValue) engine unavailable: \(error.localizedDescription)")
            return false
        }
    }

    /// Transcribe 16 kHz mono samples. Fresh decoder state per call — each
    /// call re-reads one growing utterance window, not a continuation.
    func transcribe(_ samples: [Float], version: AsrModelVersion = .v2,
                    language: Language? = nil) async -> String? {
        guard let manager, loadedVersion == Self.key(for: version) else { return nil }
        do {
            var state = try TdtDecoderState()
            let result = try await manager.transcribe(
                samples, decoderState: &state, language: language)
            return result.text
        } catch {
            mclog("[Parakeet] transcribe failed: \(error.localizedDescription)")
            return nil
        }
    }
}

/// One Parakeet transcription pipeline for one audio source, mirroring
/// RecognitionPipeline's interface. Buffers the current utterance and
/// re-transcribes the whole window ~every 0.7s (RTF ~120x makes this cheap):
/// partial results stream to the UI, and the window commits as an Utterance
/// after a silence gap that ends a sentence (see endsSentence) or at the
/// max window length.
final class ParakeetPipeline: TranscriptionPipeline, @unchecked Sendable {
    let speaker: String
    var onUtterance: ((Utterance) -> Void)?
    var onPartial: ((String) -> Void)?

    private let sessionStart: Date
    private let lock = NSLock()
    private var samples: [Float] = []          // 16k mono, uncommitted window
    private var chunkStartedAt: Date?          // wall clock of first voice
    private var lastVoiceAt: Date?
    private var newAudioSinceTick = false
    private var running = false
    private var tickTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?   // lock-guarded
    /// Tick counter for the partial-refresh throttle; touched only from the
    /// (serial) tick loop.
    private var tickCount = 0
    private let converter = AudioConverter()
    /// One long-lived converter per input format (see StreamingResampler).
    private let resampler = StreamingResampler()
    private var lastPartial = ""
    /// Voiced audio arrived after the snapshot behind `lastPartial` — when
    /// false at commit time, `lastPartial` already covers the window and the
    /// commit-time re-transcription can be skipped entirely.
    private var voicedSinceLastPartial = false

    private let voiceFloor: Float
    private let commitSilence: TimeInterval
    // Lock-guarded: a mid-call language switch retargets a live pipeline.
    private var modelVersion: AsrModelVersion
    private var languageHint: Language?
    /// While held (a model swap is loading), audio keeps accumulating but
    /// nothing is transcribed or committed — the swap loses no speech.
    private var held = false
    /// Transcribe calls in flight; a hold waits for them to drain so no
    /// window is sent to a model that is about to be unloaded.
    private var inFlight = 0
    private let maxChunkSeconds = 30.0
    private let preRollSamples = 8_000         // 0.5s kept while waiting for voice
    /// Samples in the window from before the first voiced buffer (pre-roll):
    /// sample i of the window was heard at chunkStartedAt + (i - lead) / 16k.
    private var leadSamples = 0

    // Pause-aligned windows. FluidAudio runs windows over 15 s as several
    // encoder chunks and stitches the tokens at the seams, and the 30 s cap
    // cut wherever the clock said, mid-word included. Instead: once a window
    // passes `splitAfterSeconds` it is committed up to its longest recent
    // pause, and the rest carries on as the next window. Speech with a pause
    // every few seconds (nearly all of it) therefore reaches the recogniser
    // in windows that fit one encoder pass and end between words. Speech
    // with no pause at all still grows as before, and is cut at its
    // quietest moment at `splitByTimeSeconds` rather than at the cap.
    private let splitAfterSeconds = 10.0
    private let splitByTimeSeconds = 28.0
    /// Latest cut position that keeps a window in one FluidAudio chunk.
    private let onePassSeconds = 14.5

    /// 16 kHz mono samples as they arrive, before anything else sees them
    /// (the far side's reference for BleedSuppressor). Set before start().
    var sampleTap: (([Float]) -> Void)?
    /// Replaces arriving samples; may return fewer or more than it was
    /// given (a delay line). Set before start().
    var sampleFilter: (([Float]) -> [Float])?
    /// Whatever `sampleFilter` still holds, asked for once at stop.
    var sampleDrain: (() -> [Float])?
    /// How far behind real time `sampleFilter`'s output runs; taken off
    /// the timestamps so both channels stay on one clock.
    var inputDelay: TimeInterval = 0

    /// Defaults are tuned for the microphone (room noise sets the floor).
    /// System audio is digitally silent between phrases and remote voices
    /// trail off quietly, so its pipeline passes a lower floor and a longer
    /// silence gap — otherwise sentences fragment into 2-3 word chunks that
    /// transcribe with no context.
    init(speaker: String, sessionStart: Date,
         voiceFloor: Float = 0.006, commitSilence: TimeInterval = 0.9,
         modelVersion: AsrModelVersion = .v2, languageHint: Language? = nil) {
        self.speaker = speaker
        self.sessionStart = sessionStart
        self.voiceFloor = voiceFloor
        self.commitSilence = commitSilence
        self.modelVersion = modelVersion
        self.languageHint = languageHint
    }

    func start() {
        lock.lock()
        running = true
        lock.unlock()
        // 1s tick: every partial pass costs a fixed 15s-padded encoder run
        // (FluidAudio pads short windows), so cadence is the direct CPU
        // knob. 700ms → 1s cut inference ~30% with no visible partial lag.
        tickTask = Task.detached(priority: .userInitiated) { [weak self] in
            while let self, self.isRunning {
                try? await Task.sleep(for: .seconds(1))
                await self.tick()
            }
        }
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        // The loop ends itself on `running`. Not cancelled: a commit may be
        // mid-inference in it, and its window exists nowhere else.
        tickTask = nil
        // Flush whatever is pending so the transcript tail isn't lost.
        // Strong capture on purpose: the capture manager drops its reference
        // right after stop() returns, and a weak self would let the pipeline
        // deallocate before this flush ever runs.
        let flush = Task { [self] in
            // Mid-swap the model is unloaded; flush once the switch resumes
            // (it always does), not into the gap where transcribe is nil.
            // A pass still running goes first, so lines stay in order.
            while withLock({ held || inFlight > 0 }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if let rest = sampleDrain?(), !rest.isEmpty { accept(rest) }
            await commit(force: true)
        }
        withLock { flushTask = flush }
    }

    /// After stop(): returns once every pending word has been delivered.
    func finish() async {
        await withLock { flushTask }?.value
    }

    /// Append audio from the tap/stream thread. Any format — resampled here.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard isRunning else { return }
        let converted: [Float]
        if PerfFlag.legacyResampler {
            guard let c = try? converter.resampleBuffer(buffer) else { return }
            converted = c
        } else if let c = resampler.process(buffer) {
            converted = c
        } else {
            // >2 channels or a converter that can't be built: FluidAudio's
            // per-buffer path handles those.
            guard let c = try? converter.resampleBuffer(buffer) else { return }
            converted = c
        }
        sampleTap?(converted)
        if let sampleFilter {
            let filtered = sampleFilter(converted)
            if !filtered.isEmpty { accept(filtered) }
        } else {
            accept(converted)
        }
    }

    /// Take 16 kHz mono samples into the current window.
    private func accept(_ converted: [Float]) {
        var rms: Float = 0
        converted.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress, !ptr.isEmpty else { return }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(ptr.count))
        }

        lock.lock()
        if rms > voiceFloor {
            if chunkStartedAt == nil {
                chunkStartedAt = Date().addingTimeInterval(
                    -Double(converted.count) / 16_000 - inputDelay)
                leadSamples = samples.count
            }
            lastVoiceAt = Date()
            // Only VOICED audio marks the window dirty. Silent buffers keep
            // appending (they belong in the final transcription) but must not
            // trigger a re-transcribe: each pass costs a full 15s-padded
            // encoder run no matter how little is pending, and the trailing
            // commitSilence gap alone was burning ~3 wasted passes per
            // utterance on the system-audio channel.
            newAudioSinceTick = true
            voicedSinceLastPartial = true
        }
        samples.append(contentsOf: converted)
        if chunkStartedAt == nil {
            // No voice yet: keep only a short pre-roll so the first word
            // isn't clipped but silence doesn't accumulate.
            if samples.count > preRollSamples {
                samples.removeFirst(samples.count - preRollSamples)
            }
        }
        lock.unlock()
    }

    /// An unfinished sentence can stay open for three silence windows.
    /// inFlight covers final inference after the waveform has been drained.
    var hasPendingSpeech: Bool {
        withLock { running && (chunkStartedAt != nil || inFlight > 0) }
    }

    private var isRunning: Bool {
        withLock { running }
    }

    /// Stop transcribing and wait for in-flight passes to finish. Audio
    /// keeps buffering until resume().
    func hold() async {
        withLock { held = true }
        while withLock({ inFlight > 0 }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Point the pipeline at another model or language. The pending window
    /// is re-transcribed by the new target rather than reusing a partial
    /// from the old one.
    func retarget(version: AsrModelVersion, languageHint: Language?) {
        withLock {
            modelVersion = version
            self.languageHint = languageHint
            voicedSinceLastPartial = true
            if chunkStartedAt != nil { newAudioSinceTick = true }
        }
    }

    func resume() {
        withLock { held = false }
    }

    private func transcribeCurrent(_ snapshot: [Float]) async -> String? {
        let (version, hint) = withLock { (modelVersion, languageHint) }
        return await ParakeetEngine.shared.transcribe(snapshot, version: version, language: hint)
    }

    /// Synchronous scoped locking — safe to call from async contexts.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func tick() async {
        // The whole tick is one pass: the held check and the in-flight count
        // are taken together, so after hold() drains, no window is cleared
        // and then handed to a model that's being swapped out.
        guard withLock({ () -> Bool in
            guard !held else { return false }
            inFlight += 1
            return true
        }) else { return }
        defer { withLock { inFlight -= 1 } }
        tickCount += 1
        let (hasVoice, hasNew, lastVoice, duration) = withLock {
            (chunkStartedAt != nil, newAudioSinceTick, lastVoiceAt, Double(samples.count) / 16_000)
        }
        guard isRunning, hasVoice, duration > 0.3 else { return }

        let silenceFor = lastVoice.map { Date().timeIntervalSince($0) } ?? 0
        // Sentence-aware commit: a silence gap only commits when the window
        // reads as a finished sentence. Remote voices duck under the floor
        // mid-thought (meeting apps noise-gate aggressively), and committing
        // there shredded the far side into 1-3 word chunks that transcribe
        // with no context. A mid-sentence gap instead holds the window open
        // — up to 3× the gap — so the thought re-transcribes as one piece.
        // The window cap still bounds everything.
        if duration > maxChunkSeconds
            || (silenceFor > commitSilence
                && (Self.endsSentence(lastPartial) || silenceFor > commitSilence * 3)) {
            await commit(force: false)
        } else if duration > splitAfterSeconds,
                  let cut = withLock({ pauseCut(mustCut: duration > splitByTimeSeconds) }) {
            await commit(force: false, upTo: cut)
        } else if hasNew {
            // Partial-refresh throttle: every pass re-transcribes the whole
            // window, so cost per pass grows with window age (a 25s window
            // is ~2-3 encoder runs, re-run every tick while the speaker
            // talks). Long windows refresh the on-screen partial every 2nd
            // then 3rd tick instead. Commit checks above still run at every
            // tick, so commit timing — what the transcript and tests see —
            // is unchanged; only mid-monologue partial latency stretches.
            let stride = duration > 22 ? 3 : duration > 12 ? 2 : 1
            guard tickCount % stride == 0 else { return }
            let snapshot = withLock {
                newAudioSinceTick = false
                // Cleared at snapshot time, not after the (slow) transcribe:
                // voice arriving mid-inference re-marks the flag, so a commit
                // never reuses a partial that misses audio.
                voicedSinceLastPartial = false
                return samples
            }
            guard let text = await transcribeCurrent(snapshot) else {
                // The last preview misses this audio: the commit must not
                // reuse it.
                withLock { voicedSinceLastPartial = true }
                return
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != lastPartial {
                // Kept even when Stop landed during this pass: the final
                // flush waits for it and may reuse it.
                lastPartial = trimmed
                if isRunning { onPartial?(trimmed) }
            }
        }
    }

    /// Whether the latest partial looks like a completed sentence. Parakeet
    /// punctuates reliably, so a missing terminator mid-window is strong
    /// evidence the speaker isn't done. Empty partials (no transcription
    /// tick yet) don't count as complete — the 3× silence cap covers them.
    static func endsSentence(_ text: String) -> Bool {
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while let last = trimmed.last, "\"')]".contains(last) {
            trimmed = trimmed.dropLast()
        }
        guard let last = trimmed.last else { return false }
        return ".!?…".contains(last)
    }

    /// Where to end the current window early: the middle of the longest
    /// quiet stretch in its recent audio, as a sample index. nil when there
    /// is no clear pause yet and `mustCut` is false. Call with the lock held.
    private func pauseCut(mustCut: Bool) -> Int? {
        let onePass = Int(onePassSeconds * 16_000)
        // First choice: a pause that keeps the window in one encoder pass.
        if let cut = pauseCut(before: min(samples.count, onePass), mustCut: false) { return cut }
        guard samples.count > onePass else { return nil }
        // Already too long for that: any recent pause, or at the time limit
        // the quietest moment.
        return pauseCut(before: samples.count, mustCut: mustCut)
    }

    private func pauseCut(before limit: Int, mustCut: Bool) -> Int? {
        let frame = 320                                   // 20 ms
        let from = max(leadSamples + 32_000, limit - 96_000)   // last 6 s, never the first 2 s
        guard limit - from >= 16_000 else { return nil }
        var levels: [Float] = []
        levels.reserveCapacity((limit - from) / frame)
        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            var i = from
            while i + frame <= limit {
                var rms: Float = 0
                vDSP_rmsqv(base + i, 1, &rms, vDSP_Length(frame))
                levels.append(rms)
                i += frame
            }
        }
        guard levels.count >= 10 else { return nil }
        // Quiet relative to this speaker's own level: a remote voice and a
        // room mic sit at very different absolute levels.
        let loud = levels.sorted()[levels.count * 3 / 4]
        let quiet = max(voiceFloor * 0.5, loud * 0.2)
        var best: (start: Int, length: Int)?
        var run = 0
        for (i, level) in levels.enumerated() {
            run = level < quiet ? run + 1 : 0
            // ">=": of equally long pauses the later one, for a longer line.
            if run > 0, run >= (best?.length ?? 0) { best = (i - run + 1, run) }
        }
        if let best, best.length >= 8 {                   // a pause of 160 ms or more
            return from + (best.start + best.length / 2) * frame
        }
        guard mustCut else { return nil }
        // No pause: the quietest 100 ms.
        var lowest = Float.greatestFiniteMagnitude, at = 0
        for i in 0...(levels.count - 5) {
            let sum = levels[i..<(i + 5)].reduce(0, +)
            if sum <= lowest { lowest = sum; at = i }
        }
        return from + (at + 2) * frame
    }

    /// Whether any 64 ms of `audio` is above the voice floor.
    private func hasVoice(_ audio: [Float]) -> Bool {
        let frame = 1_024
        return audio.withUnsafeBufferPointer { ptr -> Bool in
            guard let base = ptr.baseAddress else { return false }
            var i = 0
            while i + frame <= ptr.count {
                var rms: Float = 0
                vDSP_rmsqv(base + i, 1, &rms, vDSP_Length(frame))
                if rms > voiceFloor { return true }
                i += frame
            }
            return false
        }
    }

    /// The first `share` of the words: the preview covers a whole window,
    /// a pause cut commits only its start.
    static func leadingWords(of text: String, share: Double) -> String {
        guard share < 1 else { return text }
        let words = text.split(separator: " ")
        return words.prefix(Int((Double(words.count) * share).rounded())).joined(separator: " ")
    }

    /// Commit the window. `upTo`: only its first `upTo` samples; the rest
    /// stays as the start of the next window.
    private func commit(force: Bool, upTo cut: Int? = nil) async {
        let inputDelay = self.inputDelay
        let (snapshot, started, ended, reusable, share): ([Float], Date?, Date?, Bool, Double) = withLock {
            guard force || chunkStartedAt != nil else { return ([], nil, nil, false, 1) }
            if let cut, let s = chunkStartedAt, cut > leadSamples, cut < samples.count {
                let snap = Array(samples[..<cut])
                let share = Double(cut) / Double(samples.count)
                let cutAt = s.addingTimeInterval(Double(cut - leadSamples) / 16_000)
                samples.removeFirst(cut)
                if hasVoice(samples) {
                    // The remainder is a window of its own from the cut on.
                    chunkStartedAt = cutAt
                    leadSamples = 0
                    newAudioSinceTick = true
                    voicedSinceLastPartial = true
                } else {
                    // The speaker stopped at the pause: what is left is
                    // silence, and transcribing silence invents words.
                    if samples.count > preRollSamples {
                        samples.removeFirst(samples.count - preRollSamples)
                    }
                    chunkStartedAt = nil
                    lastVoiceAt = nil
                    leadSamples = 0
                    newAudioSinceTick = false
                    voicedSinceLastPartial = false
                }
                return (snap, s, cutAt, false, share)
            }
            let snap = samples
            let s = chunkStartedAt
            let e = lastVoiceAt.map { $0.addingTimeInterval(-inputDelay) }
            let r = !voicedSinceLastPartial
            samples.removeAll(keepingCapacity: true)
            chunkStartedAt = nil
            lastVoiceAt = nil
            leadSamples = 0
            newAudioSinceTick = false
            voicedSinceLastPartial = false
            return (snap, s, e, r, 1)
        }
        guard !snapshot.isEmpty else { return }

        let priorPartial = lastPartial
        lastPartial = ""
        // Keep the partial visible (and recoverable at Stop) until final
        // inference finishes. Its presence also defers turn-sensitive nudges.
        defer { onPartial?("") }

        // Voice must have been detected: a forced flush of pre-roll silence
        // makes Parakeet hallucinate short filler words ("Okay.").
        guard snapshot.count > 3_200, started != nil else { return }
        let text: String
        if reusable, !priorPartial.isEmpty {
            // No voiced audio since the last partial — the window is what the
            // partial already transcribed, so skip the second full pass. On a
            // typical call this halves commit-path inference.
            text = priorPartial
        } else {
            var fresh = await transcribeCurrent(snapshot)
            if fresh == nil {
                // The window is already out of the buffer: giving up here
                // would lose up to 30 s of speech.
                try? await Task.sleep(for: .milliseconds(300))
                fresh = await transcribeCurrent(snapshot)
            }
            if let fresh {
                text = fresh
            } else {
                mclog("[Parakeet:\(speaker)] Commit failed twice; keeping the preview text")
                text = Self.leadingWords(of: priorPartial, share: share)
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let t = max(0, (started ?? Date()).timeIntervalSince(sessionStart))
        let endT = max(t, (ended ?? Date()).timeIntervalSince(sessionStart))
        mclog("[Parakeet:\(speaker)] Commit: \(trimmed.prefix(80))")
        onUtterance?(Utterance(t: t, speaker: speaker, text: trimmed, endT: endT))
    }
}

/// Hidden debug fallback: restores FluidAudio's per-buffer resampler.
///   MM_PERF_LEGACY_RESAMPLER=1 (env), or
///   defaults write com.coach.MeetingCoach perfLegacyResampler -bool YES
enum PerfFlag {
    static let legacyResampler: Bool = {
        if let v = ProcessInfo.processInfo.environment["MM_PERF_LEGACY_RESAMPLER"] { return v == "1" }
        return UserDefaults.standard.bool(forKey: "perfLegacyResampler")
    }()
}

/// Converts the capture stream to 16 kHz mono Float32 with ONE long-lived
/// AVAudioConverter per input format.
///
/// FluidAudio's AudioConverter.resampleBuffer builds a fresh converter
/// (Mastering algorithm, max quality) for every buffer, which recomputes the
/// sinc filter coefficients each time: 0.16-0.57 ms per call at 48 kHz and
/// 2.6-3.3 ms at 44.1 kHz, ~36% of the pipeline's busy samples in `sample`.
/// A reused converter costs ~0.01-0.03 ms. Same algorithm and quality, and
/// because the filter state carries across buffers there is no per-buffer
/// edge transient either. Rebuilt only when the input format changes (mic
/// device switch). Callers serialize append() (one tap/stream thread).
final class StreamingResampler: @unchecked Sendable {
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                       channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var out: AVAudioPCMBuffer?

    /// nil when this format needs FluidAudio's fallback (>2 channels).
    func process(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        let fmt = buffer.format
        let n = Int(buffer.frameLength)
        guard n > 0 else { return [] }
        if fmt.sampleRate == 16_000, fmt.channelCount == 1,
           fmt.commonFormat == .pcmFormatFloat32, !fmt.isInterleaved,
           let ch = buffer.floatChannelData?[0] {
            // Drop any cached converter: its held-back tail is from before
            // this stretch and must not be replayed if the format flips back
            // (AirPods entering and leaving call mode).
            converter = nil
            return Array(UnsafeBufferPointer(start: ch, count: n))
        }
        guard fmt.channelCount <= 2 else { converter = nil; return nil }
        if converter == nil || inputFormat != fmt {
            guard let c = AVAudioConverter(from: fmt, to: target) else { return nil }
            c.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            c.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            converter = c
            inputFormat = fmt
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(n) * 16_000 / fmt.sampleRate) + 64
        if out == nil || out!.frameCapacity < capacity {
            out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)
        }
        guard let out else { return nil }
        out.frameLength = 0
        var fed = false
        var error: NSError?
        // .noDataNow (not .endOfStream) keeps the converter primed for the
        // next buffer: its filter history spans buffer boundaries.
        let status = converter.convert(to: out, error: &error) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true
            st.pointee = .haveData
            return buffer
        }
        guard status != .error, let ch = out.floatChannelData?[0] else {
            // Don't keep a converter that failed: rebuild on the next buffer
            // (the caller falls back to FluidAudio for this one).
            self.converter = nil
            return nil
        }
        return Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
    }
}
