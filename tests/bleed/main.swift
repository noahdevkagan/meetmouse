import Foundation

// BleedSuppressor checks on a simulated call through speakers.
//
// Two synthetic voices (different pitch, formants and rhythm; seeded, so
// every run is identical). The mic hears the user plus the far voice after
// a small room: a delay, a short decaying impulse response, a level. Both
// streams are fed in buffers with the arrival jitter of the real capture
// paths (20 ms system buffers, 85 ms mic buffers that arrive later).
//
// To try real recordings instead (16 kHz mono 16-bit WAV):
//   BLEED_FAR=far.wav BLEED_NEAR=near.wav tests/bleed/run.sh

var fail = false
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print("bleed \(name): \(ok ? "PASS" : "FAIL")\(detail.isEmpty ? "" : "  (\(detail))")")
    if !ok { fail = true }
}

struct LCG {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

let rate = 16_000

/// A speech-like signal: voiced syllables (harmonics shaped by three
/// formants that move from syllable to syllable), some noisy consonants,
/// pauses between phrases.
func voice(seconds: Double, f0: Double, formants: [Double], seed: UInt64,
           syllable: ClosedRange<Double> = 0.12...0.26) -> [Float] {
    var rng = LCG(state: seed)
    var out = [Float](repeating: 0, count: Int(seconds * Double(rate)))
    var pos = 0
    var untilPause = 6 + Int(rng.next() * 6)
    var phase = [Double](repeating: 0, count: 40)
    while pos < out.count {
        if untilPause == 0 {
            pos += Int((0.3 + rng.next() * 0.5) * Double(rate))
            untilPause = 5 + Int(rng.next() * 8)
            continue
        }
        untilPause -= 1
        let length = Int((syllable.lowerBound + rng.next() * (syllable.upperBound - syllable.lowerBound)) * Double(rate))
        let level = 0.5 + rng.next() * 0.5
        if rng.next() < 0.2 {
            // Consonant: high-passed noise.
            var last = 0.0
            for n in 0..<min(length / 2, out.count - pos) {
                let x = rng.next() * 2 - 1
                let env = sin(Double.pi * Double(n) / Double(length / 2))
                out[pos + n] += Float((x - last) * 0.25 * env * level)
                last = x
            }
            pos += length / 2
            continue
        }
        let pitch = f0 * (0.85 + rng.next() * 0.3)
        let glide = (rng.next() - 0.5) * 0.2
        let fs = formants.map { $0 * (0.8 + rng.next() * 0.4) }
        for n in 0..<min(length, out.count - pos) {
            let x = Double(n) / Double(length)
            let env = pow(sin(Double.pi * x), 0.7)
            let p = pitch * (1 + glide * x)
            var s = 0.0
            var h = 1
            while Double(h) * p < 5_000, h <= 40 {
                let f = Double(h) * p
                var gain = 0.02
                for (i, formant) in fs.enumerated() {
                    let width = 90.0 + 40.0 * Double(i)
                    gain += (1.0 / Double(i + 1)) / (1 + pow((f - formant) / width, 2))
                }
                phase[h - 1] += 2 * Double.pi * f / Double(rate)
                s += gain * sin(phase[h - 1])
                h += 1
            }
            out[pos + n] += Float(s * 0.12 * env * level)
        }
        pos += length + Int(rng.next() * 0.03 * Double(rate))
    }
    return out
}

func loadWav(_ path: String) -> [Float]? {
    guard let d = FileManager.default.contents(atPath: path), d.count > 44 else { return nil }
    // Find the "data" chunk.
    var i = 12
    while i + 8 <= d.count {
        let id = String(bytes: d[i..<(i + 4)], encoding: .ascii)
        let size = Int(d[i + 4]) | Int(d[i + 5]) << 8 | Int(d[i + 6]) << 16 | Int(d[i + 7]) << 24
        if id == "data" {
            let end = min(d.count, i + 8 + size)
            return stride(from: i + 8, to: end - 1, by: 2).map {
                Float(Int16(bitPattern: UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8)) / 32_768
            }
        }
        i += 8 + size
    }
    return nil
}

func rms(_ x: ArraySlice<Float>) -> Float {
    guard !x.isEmpty else { return 0 }
    return (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot()
}
func scaled(_ x: [Float], toSpeechRMS target: Float) -> [Float] {
    // Level of the voiced part, not of the whole clip with its pauses.
    let frames = stride(from: 0, to: x.count - 320, by: 320).map { rms(x[$0..<($0 + 320)]) }.sorted()
    let loud = frames[frames.count * 3 / 4]
    return loud > 0 ? x.map { $0 * target / loud } : x
}

/// Zero everything outside the given second ranges.
func during(_ x: [Float], _ ranges: [ClosedRange<Double>]) -> [Float] {
    var out = [Float](repeating: 0, count: x.count)
    for r in ranges {
        let a = Int(r.lowerBound * Double(rate)), b = min(x.count, Int(r.upperBound * Double(rate)))
        guard a < b else { continue }
        for n in a..<b {
            // 20 ms fades so a range edge is not a click.
            let edge = Float(min(n - a, b - 1 - n, 320)) / 320
            out[n] = x[n] * edge
        }
    }
    return out
}

/// Speakers to mic: delay, then a direct path plus a short decaying tail.
func room(_ x: [Float], delay: Double, level: Float, seed: UInt64) -> [Float] {
    var rng = LCG(state: seed)
    let taps = Int(0.08 * Double(rate))
    var ir = [Float](repeating: 0, count: taps)
    ir[0] = 1
    for n in 8..<taps {
        ir[n] = Float(rng.next() * 2 - 1) * 0.25 * exp(-Float(n) / Float(rate) / 0.02)
    }
    let shift = Int(delay * Double(rate))
    var out = [Float](repeating: 0, count: x.count)
    for n in x.indices where x[n] != 0 {
        let s = x[n] * level
        var k = 0
        while k < taps, n + shift + k < out.count {
            out[n + shift + k] += s * ir[k]
            k += 1
        }
    }
    return out
}

func noise(_ count: Int, level: Float, seed: UInt64) -> [Float] {
    var rng = LCG(state: seed)
    return (0..<count).map { _ in Float(rng.next() * 2 - 1) * level * 1.73 }
}

/// Feed both streams the way capture does and return the mic output.
func run(far: [Float], mic: [Float], suppressor: BleedSuppressor,
         farLatency: Double = 0.03, micLatency: Double = 0.12) -> [Float] {
    struct Event { let at: Double; let isFar: Bool; let range: Range<Int> }
    var events: [Event] = []
    var i = 0
    while i < far.count {
        let j = min(far.count, i + 320)
        events.append(Event(at: Double(j) / Double(rate) + farLatency, isFar: true, range: i..<j))
        i = j
    }
    i = 0
    while i < mic.count {
        let j = min(mic.count, i + 1_365)
        events.append(Event(at: Double(j) / Double(rate) + micLatency, isFar: false, range: i..<j))
        i = j
    }
    events.sort { $0.at < $1.at }
    var out: [Float] = []
    out.reserveCapacity(mic.count)
    for e in events {
        if e.isFar {
            suppressor.appendFar(Array(far[e.range]), at: e.at)
        } else {
            out.append(contentsOf: suppressor.processMic(Array(mic[e.range]), at: e.at))
        }
    }
    out.append(contentsOf: suppressor.flush())
    return out
}

func energy(_ x: [Float], _ ranges: [ClosedRange<Double>]) -> Float {
    var sum: Float = 0
    for r in ranges {
        let a = Int(r.lowerBound * Double(rate)), b = min(x.count, Int(r.upperBound * Double(rate)))
        guard a < b else { continue }
        for n in a..<b { sum += x[n] * x[n] }
    }
    return sum
}

/// Share of 85 ms buffers the mic pipeline would call voiced (RMS > 0.006).
func voicedShare(_ x: [Float], _ ranges: [ClosedRange<Double>]) -> Double {
    var voiced = 0, total = 0
    for r in ranges {
        var a = Int(r.lowerBound * Double(rate))
        let b = min(x.count, Int(r.upperBound * Double(rate)))
        while a + 1_365 <= b {
            total += 1
            if rms(x[a..<(a + 1_365)]) > 0.006 { voiced += 1 }
            a += 1_365
        }
    }
    return total > 0 ? Double(voiced) / Double(total) : 0
}

// ---------------------------------------------------------------- material

let seconds = 64.0
let env = ProcessInfo.processInfo.environment
func clip(_ key: String, _ make: () -> [Float]) -> [Float] {
    if let path = env[key], let w = loadWav(path) {
        var x = w
        while x.count < Int(seconds) * rate { x += w }
        return Array(x.prefix(Int(seconds) * rate))
    }
    return make()
}
let farVoice = scaled(clip("BLEED_FAR") {
    voice(seconds: seconds, f0: 118, formants: [520, 1_480, 2_500], seed: 7)
}, toSpeechRMS: 0.08)
let nearVoice = scaled(clip("BLEED_NEAR") {
    voice(seconds: seconds, f0: 205, formants: [700, 1_900, 2_900], seed: 99, syllable: 0.10...0.22)
}, toSpeechRMS: 0.05)

// Who talks when (seconds).
let farTalks: [ClosedRange<Double>] = [0...14, 20...27, 28...34, 44...52, 56...60]
let nearTalks: [ClosedRange<Double>] = [15...19.5, 28...34, 36...43, 53...55.5, 60.5...64]
let farOnly: [ClosedRange<Double>] = [20.2...27, 44.2...52, 56.2...60]   // after warm-up
let nearOnly: [ClosedRange<Double>] = [15...19.5, 36...43, 53...55.5, 60.5...64]
let both: [ClosedRange<Double>] = [28...34]

let far = during(farVoice, farTalks)
let near = during(nearVoice, nearTalks)

func scenario(_ name: String, bleedLevel: Float, delay: Double = 0.045,
              micLatency: Double = 0.12, farLatency: Double = 0.03,
              minRemoved: Float = 0.95, minKeptOver: Float = 0.85, expectCoupled: Bool = true) {
    let bleed = bleedLevel > 0 ? room(far, delay: delay, level: bleedLevel, seed: 5) : far.map { _ in 0 }
    let hiss = noise(far.count, level: 0.0006, seed: 3)
    let mic = zip(zip(near, bleed), hiss).map { $0.0.0 + $0.0.1 + $0.1 }
    let s = BleedSuppressor()
    let out = run(far: far, mic: mic, suppressor: s, farLatency: farLatency, micLatency: micLatency)
    let stats = s.snapshot

    check("\(name): output is the input, delayed", out.count == mic.count)
    // Compare the output against the input region by region. The output
    // carries no extra delay once flushed: same sample positions.
    let bleedIn = energy(mic, farOnly), bleedOut = energy(out, farOnly)
    let nearIn = energy(mic, nearOnly), nearOut = energy(out, nearOnly)
    // While both talk, what counts is the user's part of the mix: project
    // onto the user's clean signal (the bleed is uncorrelated with it).
    let bothIn = energy(zip(mic, near).map { ($0 * $1).magnitude.squareRoot() }, both)
    let bothOut = energy(zip(out, near).map { ($0 * $1).magnitude.squareRoot() * ($0 * $1 < 0 ? 0 : 1) }, both)
    let removed = bleedIn > 0 ? 1 - bleedOut / bleedIn : 0
    let detail = String(format: "delay %.0f ms, corr %.2f, bleed removed %.0f%%, voiced buffers %.0f%% -> %.0f%%, user alone kept %.1f%%, talking over kept %.0f%%",
                        stats.delay * 1_000, stats.correlation, removed * 100,
                        voicedShare(mic, farOnly) * 100, voicedShare(out, farOnly) * 100,
                        nearOut / max(nearIn, 1e-12) * 100, bothOut / max(bothIn, 1e-12) * 100)
    check("\(name): coupling \(expectCoupled ? "found" : "not claimed")",
          stats.coupled == expectCoupled, detail)
    if expectCoupled {
        check("\(name): bleed silenced", removed >= minRemoved)
        check("\(name): bleed no longer reads as voiced", voicedShare(out, farOnly) <= 0.08)
    } else {
        check("\(name): nothing silenced", stats.silencedFrames == 0 && out == mic)
    }
    check("\(name): the user alone is untouched", nearOut >= 0.99 * nearIn)
    check("\(name): the user talking over the far side is kept", bothOut >= minKeptOver * bothIn)
}

// Typical laptop: bleed well under the user's level.
scenario("speakers, moderate volume", bleedLevel: 0.25)
// Loud speakers: bleed about as loud as the user. Known cost: while both
// talk at once, part of the user's speech is silenced with the bleed (the
// recogniser could not have read that mix either).
scenario("speakers, loud", bleedLevel: 0.6, minKeptOver: 0.45)
// Quiet bleed near the voice floor (what the field logs describe).
scenario("speakers, quiet", bleedLevel: 0.1)
// The two capture paths share no frame grid: whatever the acoustic delay,
// the result has to hold (a 16 ms frame is 4 steps of 4 ms).
for extra in [0.004, 0.008, 0.012] {
    scenario(String(format: "speakers, quiet, delay +%.0f ms", extra * 1_000), bleedLevel: 0.1, delay: 0.045 + extra)
    scenario(String(format: "speakers, moderate, delay +%.0f ms", extra * 1_000), bleedLevel: 0.25, delay: 0.045 + extra)
}
// The mic path is the slower one by a wide margin, and the other way round.
scenario("mic arrives late", bleedLevel: 0.25, micLatency: 0.45)
scenario("system audio arrives late", bleedLevel: 0.25, micLatency: 0.05, farLatency: 0.14)
// Headphones: the mic never hears the far side.
scenario("headphones", bleedLevel: 0, expectCoupled: false)

// Headphones plugged in halfway: the bleed stops at 30 s. Within a few
// seconds the suppressor has to notice and stand down.
do {
    let bleed = room(during(far, [0...30]), delay: 0.045, level: 0.25, seed: 5)
    let hiss = noise(far.count, level: 0.0006, seed: 3)
    let mic = zip(zip(near, bleed), hiss).map { $0.0.0 + $0.0.1 + $0.1 }
    let s = BleedSuppressor()
    let out = run(far: far, mic: mic, suppressor: s)
    // From 52 s on (far side talking 44-52 with no bleed) the user is alone
    // on the mic, with or without the far side talking.
    let late: [ClosedRange<Double>] = [53...55.5, 56...64]
    check("headphones plugged in mid-call: stands down",
          !s.snapshot.coupled && energy(out, late) >= 0.999 * energy(mic, late))
}

// Headphones, and a remote participant on speakers: the user's own voice
// comes back in the system audio 300 ms after the mic heard it. The two
// streams are correlated, but the mic leads. That is not bleed, and nothing
// the user says may be silenced.
do {
    let returned = room(near, delay: 0.3, level: 0.4, seed: 11)
    let farWithReturn = zip(far, returned).map { $0 + $1 }
    let mic = zip(near, noise(near.count, level: 0.0006, seed: 3)).map { $0 + $1 }
    let s = BleedSuppressor()
    let out = run(far: farWithReturn, mic: mic, suppressor: s)
    check("remote echo of the user: not taken for bleed",
          !s.snapshot.coupled && s.snapshot.silencedFrames == 0 && out == mic,
          String(format: "corr %.2f", s.snapshot.correlation))
}

if fail { print("BLEED GATE FAILED"); exit(1) }
print("bleed: all checks passed")
