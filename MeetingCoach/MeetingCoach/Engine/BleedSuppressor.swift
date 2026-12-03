import Foundation

/// Keeps the far side's voice out of the microphone channel when a call
/// plays through speakers, using the system audio as the reference.
///
/// Why this exists: voice processing (Apple's echo canceller) stays off (it
/// ducks the call), so on speakers the mic hears the far side. Everything
/// downstream then works on text: the echo filter has to recognise bleed
/// after it was transcribed, from a degraded copy, often before the system
/// channel has published the words. And the user's own words are
/// transcribed out of a mix of two voices. This works one step earlier, on
/// the audio: a mic frame whose energy the far side accounts for is
/// silenced, so the recogniser never hears the bleed.
///
/// How: both streams are cut into 16 ms frames and reduced to energy in 11
/// frequency bands. Three things are learned from the call itself:
///
///  - the delay between a sound in the system stream and its arrival at the
///    mic (envelope correlation over the last few seconds),
///  - per band, how loud the far side arrives at the mic (the median ratio
///    of mic to system energy while the far side is talking: the user talks
///    over the far side far less than half the time, so the median frame is
///    bleed alone),
///  - the room's noise floor per band (running minimum).
///
/// A mic frame is "bleed" when, after removing the noise floor and a
/// generous prediction of the bleed, little of its energy is left. The
/// user's voice adds energy the far side cannot explain, in bands where the
/// two voices differ at that instant, and passes. Speech has to persist for
/// a few frames to open the gate, and the gate stays open briefly after, so
/// word edges are kept.
///
/// Fail-safe by construction: nothing is changed until the two streams are
/// measurably coupled (correlated envelopes at a stable delay). On
/// headphones they never are, so audio passes through untouched, only
/// later by `latency`. While the far side is silent every frame passes.
///
/// Not an echo canceller: when both talk at once the frame passes with the
/// bleed in it. Pure Swift (no Accelerate) so the same file runs in the
/// Linux test rig (tests/bleed).
final class BleedSuppressor: @unchecked Sendable {

    /// Output is the input delayed by about this much (the far stream has to
    /// arrive first, and an onset needs a few frames to be confirmed).
    static let latency: TimeInterval = 0.5

    struct Stats: Sendable {
        var coupled = false
        /// Seconds the mic lags the system stream (arrival clock).
        var delay: TimeInterval = 0
        var correlation: Double = 0
        /// Mic frames judged while the far side was audible.
        var judgedFrames = 0
        var silencedFrames = 0
    }

    // MARK: Tuning

    private let hop = 256                          // 16 ms at 16 kHz
    private let hopSeconds = 256.0 / 16_000.0
    private let bandCount = 11
    /// Far side counts as audible above this RMS (the Them voice floor).
    private let farFloorMS: Float = 0.002 * 0.002
    /// The system stream is analysed every 8 ms (half-overlapping frames),
    /// so the frame nearest a mic frame is never more than 4 ms off: the
    /// two capture paths share no frame grid.
    private let farHop = 128
    private let farHopSeconds = 128.0 / 16_000.0
    /// Bleed tail: per-frame (8 ms) decay of the far energy held for prediction.
    private let farDecay: Float = 0.775
    /// Wait this long for the system stream before judging a mic frame.
    private let farWait: TimeInterval = 0.34
    /// Delay search range (mic after system, seconds). Bleed is causal: the
    /// mic hears a sound after the system stream carried it, so the range is
    /// positive apart from 100 ms of allowance for the system stream being
    /// delivered later than the mic's. It must not reach further back: when
    /// a remote participant's speakers return the user's own voice, the
    /// system stream carries it 200 ms or more AFTER the mic did, and a
    /// search that accepted that would learn to silence the user.
    private let minLag = -0.1, maxLag = 0.6
    private let correlationWindow = 375            // 6 s of frames
    private let goodCorrelation = 0.5
    private let badCorrelation = 0.25
    /// Prediction head-room over the median bleed level.
    /// The bleed ceiling per band is the median level times a head-room
    /// factor taken from how much the level varies (median over lower
    /// quartile, to the power 1.5): a steady path gets a tight ceiling, a
    /// reverberant one a loose one. The lower half of the distribution is
    /// used because the user's voice only ever adds to the upper half.
    private let headRoomPower = 1.5
    private let minHeadRoom: Float = 2, maxHeadRoom: Float = 6
    /// Share of a frame's energy that must be unexplained to be the user.
    private let nearShare: Float = 0.3
    /// And how loud that unexplained part must be (RMS 0.003).
    private let nearFloorMS: Float = 0.003 * 0.003
    private let confirmWindow = 6, confirmCount = 3
    private let preOpen = 2, holdOpen = 10
    private let minRatios = 120

    // MARK: State (lock-guarded)

    private let lock = NSLock()
    private let fft = SmallFFT(size: 256)

    private struct FarFrame {
        let t: TimeInterval
        let amp: Float                              // sqrt of mean square
        let held: [Float]                           // per band, with decay
        let heldMS: Float
    }
    private var far: [FarFrame] = []
    private var farCarry: [Float] = []
    private var farClock = StreamClock()
    private var farHeld: [Float]
    private var farHeldMS: Float = 0

    private enum Verdict { case pass, near, bleed }
    private struct MicFrame {
        let t: TimeInterval
        var samples: [Float]
        let bands: [Float]
        let ms: Float
        var verdict: Verdict?
    }
    private var pending: [MicFrame] = []
    private var micCarry: [Float] = []
    private var micClock = StreamClock()
    /// (time, amplitude) of recent mic frames, for the delay search.
    private var micEnvelope: [(t: TimeInterval, amp: Float)] = []

    private var noiseCurrent: [Float]
    private var noisePrevious: [Float]
    private var noiseCount = 0

    private var ratios: [[Float]] = []
    private var ratioCursor = 0
    private var ratioSkip = false
    private var gains: [Float]?
    /// Median bleed level per band (the ceiling in `gains` without head-room).
    private var medians: [Float]?
    /// Since the last delay search: frames judged, and frames where the
    /// bleed the path should have produced was simply not there.
    private var pathFrames = 0, pathMissing = 0
    private var framesSinceGains = 0

    private var lockedLag: TimeInterval?
    private var candidateLag: TimeInterval?
    private var candidateHits = 0
    private var evidence = 0
    private var framesSinceSearch = 0

    private var hold = 0
    private var lastGain: Float = 1
    private var stats = Stats()

    init() {
        farHeld = Array(repeating: 0, count: 11)
        noiseCurrent = Array(repeating: .greatestFiniteMagnitude, count: 11)
        noisePrevious = Array(repeating: .greatestFiniteMagnitude, count: 11)
    }

    var snapshot: Stats { lock.lock(); defer { lock.unlock() }; return stats }

    // MARK: Input

    /// System audio, 16 kHz mono. `arrival`: when this buffer's last sample
    /// arrived, on any clock shared with `processMic`.
    func appendFar(_ samples: [Float], at arrival: TimeInterval) {
        guard !samples.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var t = farClock.advance(count: samples.count, arrival: arrival, carried: farCarry.count)
        farCarry.append(contentsOf: samples)
        var offset = 0
        while farCarry.count - offset >= hop {
            let (bands, ms) = analyze(farCarry, offset)
            for b in 0..<bandCount { farHeld[b] = max(bands[b], farHeld[b] * farDecay) }
            farHeldMS = max(ms, farHeldMS * farDecay)
            far.append(FarFrame(t: t, amp: ms.squareRoot(), held: farHeld, heldMS: farHeldMS))
            offset += farHop
            t += farHopSeconds
        }
        farCarry.removeFirst(offset)
        // 8 s of history covers the correlation window plus the lag range.
        if far.count > 1_200 { far.removeFirst(far.count - 1_000) }
    }

    /// Mic audio, 16 kHz mono. Returns the audio that is now decided:
    /// earlier input, delayed by about `latency`, with bleed silenced.
    func processMic(_ samples: [Float], at arrival: TimeInterval) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        if !samples.isEmpty {
            var t = micClock.advance(count: samples.count, arrival: arrival, carried: micCarry.count)
            micCarry.append(contentsOf: samples)
            var offset = 0
            while micCarry.count - offset >= hop {
                let (bands, ms) = analyze(micCarry, offset)
                trackNoise(bands)
                pending.append(MicFrame(t: t, samples: Array(micCarry[offset..<(offset + hop)]),
                                        bands: bands, ms: ms, verdict: nil))
                micEnvelope.append((t, ms.squareRoot()))
                offset += hop
                t += hopSeconds
            }
            micCarry.removeFirst(offset)
            if micEnvelope.count > 500 { micEnvelope.removeFirst(micEnvelope.count - correlationWindow) }
        }
        judge(upTo: arrival - farWait)
        return release(all: false)
    }

    /// Everything still held (call once, at the end of capture).
    func flush() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        judge(upTo: .greatestFiniteMagnitude)
        var out = release(all: true)
        out.append(contentsOf: micCarry)
        micCarry.removeAll()
        return out
    }

    // MARK: Judging

    private func judge(upTo limit: TimeInterval) {
        for i in pending.indices where pending[i].verdict == nil {
            guard pending[i].t <= limit else { break }
            framesSinceSearch += 1
            if framesSinceSearch >= 62 {             // about once a second
                framesSinceSearch = 0
                searchDelay(endingAt: pending[i].t)
            }
            pending[i].verdict = verdict(for: pending[i])
        }
    }

    private func verdict(for frame: MicFrame) -> Verdict {
        guard let lag = lockedLag, let source = farFrame(at: frame.t - lag)?.frame else { return .pass }
        let held = source.held
        let heldMS = source.heldMS
        guard heldMS > farFloorMS else { return .pass }

        learnGains(mic: frame.bands, far: held)
        // Levels are learned from the first sign of a path; nothing is
        // silenced until the path has been confirmed several times over.
        guard let gains, let medians else { return .pass }

        var unexplained: Float = 0, total: Float = 0, expected: Float = 0
        for b in 0..<bandCount {
            let noise = noiseFloor(b)
            let signal = max(0, frame.bands[b] - noise)
            total += signal
            expected += medians[b] * held[b]
            unexplained += max(0, frame.bands[b] - 1.5 * noise - gains[b] * held[b])
        }
        // Is the path still there? The far side is audible, and the mic
        // holds next to nothing of what it used to pick up.
        pathFrames += 1
        if total < 0.05 * expected { pathMissing += 1 }

        guard evidence >= 3 else { return .pass }
        stats.judgedFrames += 1
        guard total > 0 else { return .bleed }
        return unexplained >= nearShare * total && unexplained >= nearFloorMS ? .near : .bleed
    }

    private func learnGains(mic: [Float], far held: [Float]) {
        // Every other frame: twice the memory for the same storage.
        ratioSkip.toggle()
        if !ratioSkip {
            var r = [Float](repeating: 0, count: bandCount)
            for b in 0..<bandCount { r[b] = held[b] > 1e-12 ? mic[b] / held[b] : -1 }
            if ratios.count < 600 {
                ratios.append(r)
            } else {
                ratios[ratioCursor] = r
                ratioCursor = (ratioCursor + 1) % 600
            }
        }
        framesSinceGains += 1
        guard ratios.count >= minRatios, gains == nil || framesSinceGains >= 62 else { return }
        framesSinceGains = 0
        var g = [Float](repeating: 0, count: bandCount)
        var m = [Float](repeating: 0, count: bandCount)
        for b in 0..<bandCount {
            let column = ratios.map { $0[b] }.filter { $0 >= 0 }.sorted()
            guard !column.isEmpty else { continue }
            let median = column[column.count / 2]
            let quartile = max(column[column.count / 4], median * 0.02)
            let spread = quartile > 0 ? median / quartile : 1
            let headRoom = min(maxHeadRoom, max(minHeadRoom, Float(pow(Double(spread), headRoomPower))))
            g[b] = median * headRoom
            m[b] = median
        }
        gains = g
        medians = m
    }

    private func trackNoise(_ bands: [Float]) {
        for b in 0..<bandCount { noiseCurrent[b] = min(noiseCurrent[b], bands[b]) }
        noiseCount += 1
        if noiseCount >= 100 {                       // 1.6 s blocks, 3.2 s memory
            noisePrevious = noiseCurrent
            noiseCurrent = Array(repeating: .greatestFiniteMagnitude, count: bandCount)
            noiseCount = 0
        }
    }

    private func noiseFloor(_ b: Int) -> Float {
        let n = min(noiseCurrent[b], noisePrevious[b])
        return n == .greatestFiniteMagnitude ? 0 : n
    }

    // MARK: Delay and coupling

    /// Correlate the mic's loudness envelope with the system stream's at
    /// every candidate delay. Slow trends are removed first, so what has to
    /// match is the syllable-by-syllable shape: two people taking turns do
    /// not produce it, the same voice arriving twice does.
    private func searchDelay(endingAt end: TimeInterval) {
        let window = micEnvelope.filter { $0.t <= end }.suffix(correlationWindow)
        guard window.count >= 180 else { return }    // 3 s minimum
        let mic = detrended(window.map(\.amp))
        let times = window.map(\.t)
        var best = -1.0, bestLag = 0.0
        var farActive = 0
        // Coarse steps over the whole range, then 4 ms steps around the best.
        var lags: [TimeInterval] = []
        var lag = minLag
        while lag <= maxLag + 1e-9 { lags.append(lag); lag += hopSeconds }
        var refined = false
        var next = 0
        while true {
            if next == lags.count {
                guard !refined, best >= badCorrelation else { break }
                refined = true
                for step in [-3, -2, -1, 1, 2, 3] {
                    let fine = bestLag + Double(step) * 0.004
                    if fine >= minLag - 1e-9, fine <= maxLag + 1e-9 { lags.append(fine) }
                }
                continue
            }
            let lag = lags[next]
            next += 1
            var series = [Float](repeating: 0, count: times.count)
            var audible = [Bool](repeating: false, count: times.count)
            var active = 0, missing = 0
            for (i, t) in times.enumerated() {
                if let f = farFrame(at: t - lag) {
                    series[i] = f.frame.amp
                    if f.frame.heldMS > farFloorMS { audible[i] = true; active += 1 }
                } else {
                    missing += 1
                }
            }
            // Only frames where the far side is audible are compared: the
            // user's own turns say nothing about the path and would drown
            // a quiet bleed.
            if missing * 4 < times.count, active >= 60 {
                farActive = max(farActive, active)
                let c = correlation(mic, detrended(series), where: audible)
                if c > best { best = c; bestLag = lag }
            }
        }
        // The path is gone (headphones plugged in, speakers muted) when the
        // far side keeps talking and the mic no longer picks it up. A poor
        // correlation alone does not say that once levels are known: the
        // user talking over the far side looks the same.
        let pathGone = pathFrames >= 30 && pathMissing * 5 >= pathFrames * 3
        let pathKnown = gains != nil
        pathFrames = 0; pathMissing = 0
        if pathGone { evidence = max(0, evidence - 1) }
        defer {
            stats.coupled = lockedLag != nil && evidence >= 3
            stats.delay = lockedLag ?? 0
        }
        // No far speech in the window says nothing either way.
        guard farActive >= 60 else { return }
        stats.correlation = best
        if best >= goodCorrelation {
            let near = { (a: TimeInterval, b: TimeInterval) in abs(a - b) <= 2 * self.hopSeconds + 1e-9 }
            if let current = lockedLag, near(current, bestLag) {
                evidence = min(8, evidence + 1)
                lockedLag = bestLag
                candidateLag = nil
            } else if lockedLag == nil {
                lockedLag = bestLag
                evidence = 1
            } else if let candidate = candidateLag, near(candidate, bestLag) {
                candidateHits += 1
                if candidateHits >= 2 {
                    // A new path (device change, stream restart): levels
                    // learned on the old one no longer apply.
                    lockedLag = bestLag
                    evidence = 1
                    candidateLag = nil
                    ratios.removeAll(); ratioCursor = 0; gains = nil; medians = nil
                }
            } else {
                candidateLag = bestLag
                candidateHits = 0
            }
        } else if best < badCorrelation, !pathKnown {
            evidence = max(0, evidence - 1)
        }
    }

    private func detrended(_ x: [Float]) -> [Float] {
        let half = 15
        var prefix = [Float](repeating: 0, count: x.count + 1)
        for i in x.indices { prefix[i + 1] = prefix[i] + x[i] }
        return x.indices.map { i in
            let lo = max(0, i - half), hi = min(x.count, i + half + 1)
            return x[i] - (prefix[hi] - prefix[lo]) / Float(hi - lo)
        }
    }

    private func correlation(_ a: [Float], _ b: [Float], where use: [Bool]) -> Double {
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in a.indices where use[i] {
            ab += Double(a[i] * b[i]); aa += Double(a[i] * a[i]); bb += Double(b[i] * b[i])
        }
        guard aa > 0, bb > 0 else { return 0 }
        return ab / (aa * bb).squareRoot()
    }

    /// The far frame nearest to `t`, when one exists within a frame of it.
    private func farFrame(at t: TimeInterval) -> (frame: FarFrame, index: Int)? {
        guard !far.isEmpty else { return nil }
        var lo = 0, hi = far.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if far[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        var best = min(lo, far.count - 1)
        if lo > 0, abs(far[lo - 1].t - t) < abs(far[best].t - t) { best = lo - 1 }
        return abs(far[best].t - t) <= farHopSeconds ? (far[best], best) : nil
    }

    // MARK: Output

    private func isConfirmedOnset(_ i: Int) -> Bool {
        guard pending[i].verdict == .near else { return false }
        var count = 0
        for k in i..<min(pending.count, i + confirmWindow) where pending[k].verdict != .bleed {
            count += 1
        }
        return count >= confirmCount
    }

    private func release(all: Bool) -> [Float] {
        var out: [Float] = []
        var released = 0
        let lookahead = preOpen + confirmWindow
        while released < pending.count {
            let i = released
            if !all {
                guard i + lookahead < pending.count, pending[i + lookahead].verdict != nil else { break }
            }
            var gain: Float = 1
            let verdict = pending[i].verdict ?? .pass
            if verdict != .pass {
                var open = false
                for k in i...min(pending.count - 1, i + preOpen) where pending[k].verdict != nil {
                    if isConfirmedOnset(k) { open = true; break }
                }
                if open {
                    hold = holdOpen
                } else if hold > 0 {
                    hold -= 1
                    open = true
                }
                gain = open ? 1 : 0
                if !open { stats.silencedFrames += 1 }
            }
            let frame = pending[i].samples
            if gain == 1, lastGain == 1 {
                out.append(contentsOf: frame)
            } else {
                // Short ramp at gate edges: no clicks for the recogniser.
                let ramp = 64
                for (n, s) in frame.enumerated() {
                    let g = n < ramp ? lastGain + (gain - lastGain) * Float(n + 1) / Float(ramp) : gain
                    out.append(s * g)
                }
            }
            lastGain = gain
            released += 1
        }
        pending.removeFirst(released)
        return out
    }

    // MARK: Analysis

    /// Band edges in FFT bins (62.5 Hz each): 125 Hz to 8 kHz.
    private static let edges = [2, 4, 6, 8, 11, 16, 22, 32, 45, 64, 90, 128]

    /// Energy per band and the frame's mean square, both in the units of
    /// squared sample amplitude.
    private func analyze(_ buffer: [Float], _ offset: Int) -> (bands: [Float], ms: Float) {
        var ms: Float = 0
        for n in 0..<hop { ms += buffer[offset + n] * buffer[offset + n] }
        ms /= Float(hop)
        let power = fft.powerSpectrum(buffer, offset)
        var bands = [Float](repeating: 0, count: bandCount)
        for b in 0..<bandCount {
            var sum: Float = 0
            for k in Self.edges[b]..<Self.edges[b + 1] { sum += power[k] }
            bands[b] = sum
        }
        return (bands, ms)
    }
}

/// Labels a stream's samples with time by counting them, anchored to when
/// buffers arrive. Counting keeps the label steady (arrival times jitter by
/// a buffer); the anchor moves only when the two disagree by a quarter
/// second (a restarted stream, a stall).
private struct StreamClock {
    private var next: TimeInterval?

    /// Returns the time of the first sample not yet framed. `carried`:
    /// samples from earlier buffers still waiting for a full frame.
    mutating func advance(count: Int, arrival: TimeInterval, carried: Int) -> TimeInterval {
        let duration = Double(count) / 16_000
        let start = arrival - duration
        let expected = next ?? start
        let begin = abs(expected - start) > 0.25 ? start : expected
        next = begin + duration
        return begin - Double(carried) / 16_000
    }
}

/// Radix-2 FFT with a Hann window, sized once. Returns power per bin scaled
/// so the bins of a frame add up to about its mean square.
private final class SmallFFT {
    private let n: Int
    private let window: [Float]
    private let cosTable: [Float]
    private let sinTable: [Float]
    private let reversed: [Int]
    private let scale: Float
    private var re: [Float]
    private var im: [Float]

    init(size: Int) {
        n = size
        window = (0..<size).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(size)) }
        cosTable = (0..<size / 2).map { cos(2 * Float.pi * Float($0) / Float(size)) }
        sinTable = (0..<size / 2).map { -sin(2 * Float.pi * Float($0) / Float(size)) }
        var bits = 0
        while (1 << bits) < size { bits += 1 }
        reversed = (0..<size).map { i in
            var r = 0
            for b in 0..<bits where i & (1 << b) != 0 { r |= 1 << (bits - 1 - b) }
            return r
        }
        scale = 2 / (Float(size) * window.reduce(0) { $0 + $1 * $1 })
        re = Array(repeating: 0, count: size)
        im = Array(repeating: 0, count: size)
    }

    func powerSpectrum(_ buffer: [Float], _ offset: Int) -> [Float] {
        for i in 0..<n {
            re[reversed[i]] = buffer[offset + i] * window[i]
            im[reversed[i]] = 0
        }
        var length = 2
        while length <= n {
            let step = n / length
            var start = 0
            while start < n {
                for k in 0..<(length / 2) {
                    let c = cosTable[k * step], s = sinTable[k * step]
                    let a = start + k, b = a + length / 2
                    let tr = re[b] * c - im[b] * s
                    let ti = re[b] * s + im[b] * c
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
                start += length
            }
            length *= 2
        }
        var power = [Float](repeating: 0, count: n / 2 + 1)
        for k in 0...(n / 2) {
            let r = re[k], i = im[k]
            power[k] = (r * r + i * i) * scale
        }
        return power
    }
}
