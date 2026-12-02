import Foundation

/// Stop-time cleanup of the transcript, once both channels are complete.
///
/// The live path has to decide about a mic line the moment it commits, and
/// the mic commits first (0.9 s gap against the system channel's 2.0 s), so
/// the far side's words are often not known yet when its echo arrives
/// through the speakers. At Stop nothing is racing: every "Them" line is in,
/// with its time span. This pass
///
///  1. removes "You" sentences that repeat far-side speech they overlap in
///     time, and cuts copied runs out of sentences that mix the user's own
///     words with echo;
///  2. rejoins a sentence that a short interjection from the other side had
///     split into two lines.
///
/// It also owns the two rules that keep lines whole and in order while live:
/// `sortedByTime` and `snappedCut` (where a multi-speaker line is divided).
///
/// Pure logic over `Utterance`; covered by tests/echo.
enum TranscriptReconciler {

    struct Outcome {
        var utterances: [Utterance]
        /// Words removed from "You" lines as echo of the far side.
        var echoWordsRemoved = 0
        /// Lines rejoined across an interjection.
        var sentencesRejoined = 0
    }

    // MARK: - Tuning

    /// Far speech this long before a mic line can still be its source (the
    /// same slack the live filter uses).
    private static let leadSlack: TimeInterval = 3
    private static let trailSlack: TimeInterval = 2
    /// Live rule: at most 25% word edits, exact for 3 to 4 words.
    private static let strictErrors = 0.25
    /// When most of the mic line was spoken WHILE the far side was talking,
    /// the same words on both channels are echo with far higher odds, so a
    /// worse transcription of the bleed is still accepted as a match.
    private static let looseErrors = 0.4
    private static let looseOverlapShare = 0.6
    /// A copied run inside an otherwise genuine sentence: this many words in
    /// a row, word for word.
    private static let minCopiedRun = 5
    /// An interjection that may sit inside someone else's sentence.
    private static let interjectionWords = 3
    private static let rejoinGap: TimeInterval = 2

    // MARK: - Order

    /// Start-time order. Stable, so lines with the same start keep the
    /// order they arrived in.
    static func sortedByTime(_ utterances: [Utterance]) -> [Utterance] {
        var sorted = true
        for i in utterances.indices.dropFirst() where utterances[i].t < utterances[i - 1].t {
            sorted = false
            break
        }
        if sorted { return utterances }
        return utterances.enumerated()
            .sorted { $0.element.t != $1.element.t ? $0.element.t < $1.element.t : $0.offset < $1.offset }
            .map(\.element)
    }

    // MARK: - Cutting a line between speakers

    /// Where to cut `words` when `target` words belong to the first speaker.
    /// The share of time each voice spoke only says roughly where the change
    /// is; people change at sentence ends, so the cut moves to the nearest
    /// one (failing that, the nearest comma) within a quarter of the line.
    /// `lower` is the first index this cut may use.
    static func snappedCut(words: [Substring], target: Int, lower: Int = 1) -> Int {
        let upper = words.count - 1
        guard lower <= upper else { return max(0, min(target, words.count)) }
        let target = max(lower, min(target, upper))
        let reach = max(2, words.count / 4)
        func nearest(_ isBreak: (Substring) -> Bool) -> Int? {
            for d in 0...reach {
                for k in [target - d, target + d] where k >= lower && k <= upper {
                    if isBreak(words[k - 1]) { return k }
                }
            }
            return nil
        }
        return nearest { endsSentence(String($0)) }
            ?? nearest { $0.hasSuffix(",") || $0.hasSuffix(";") || $0.hasSuffix(":") }
            ?? target
    }

    static func endsSentence(_ text: String) -> Bool {
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while let last = trimmed.last, "\"')]".contains(last) { trimmed = trimmed.dropLast() }
        guard let last = trimmed.last else { return false }
        return ".!?…".contains(last)
    }

    // MARK: - Stop-time pass

    /// `dualChannel`: the mic is "You" and system audio is everyone else.
    /// Without that there is no second channel to compare against and only
    /// the rejoin runs. `pinned` rows (labeled by the user) are never
    /// changed or merged.
    static func finalize(_ utterances: [Utterance], dualChannel: Bool,
                         pinned: Set<UUID> = []) -> Outcome {
        var out = Outcome(utterances: sortedByTime(utterances))
        if dualChannel { removeEchoes(&out, pinned: pinned) }
        rejoinSplitSentences(&out, pinned: pinned)
        return out
    }

    // MARK: Echo with hindsight

    private static func removeEchoes(_ out: inout Outcome, pinned: Set<UUID>) {
        let far = out.utterances.filter { !$0.isYou }
        guard !far.isEmpty else { return }
        var result: [Utterance] = []
        result.reserveCapacity(out.utterances.count)
        for u in out.utterances {
            guard u.isYou, !pinned.contains(u.id) else { result.append(u); continue }
            let near = far.filter { $0.t < u.endT + trailSlack && $0.endT > u.t - leadSlack }
            guard !near.isEmpty else { result.append(u); continue }
            // One ordered phrase: bleed of a sentence can straddle two far
            // commits. Lines here are adjacent in time, so nothing unrelated
            // is joined.
            let farWords = near.flatMap { EchoFilter.words($0.text) }
            let overlap = near.reduce(0.0) { $0 + max(0, min(u.endT, $1.endT) - max(u.t, $1.t)) }
            let spokenOver = u.duration > 0
                ? overlap / u.duration >= looseOverlapShare
                : near.contains { $0.t <= u.t && $0.endT >= u.t }
            let errors = spokenOver ? looseErrors : strictErrors

            var kept: [String] = []
            var keptWords = 0, totalWords = 0
            for sentence in EchoFilter.sentences(u.text) {
                let ws = EchoFilter.words(sentence)
                totalWords += ws.count
                if ws.count >= 3, isEcho(ws, of: farWords, errorFraction: errors) { continue }
                let cleaned = spokenOver ? removingCopiedRuns(from: sentence, far: farWords) : sentence
                let cleanedWords = EchoFilter.words(cleaned).count
                guard cleanedWords > 0 else { continue }
                kept.append(cleaned)
                keptWords += cleanedWords
            }
            guard keptWords < totalWords else { result.append(u); continue }
            out.echoWordsRemoved += totalWords - keptWords
            guard keptWords > 0 else { continue }
            let fraction = Double(keptWords) / Double(totalWords)
            result.append(Utterance(t: u.t, speaker: u.speaker,
                                    text: kept.joined(separator: " "),
                                    endT: u.t + u.duration * fraction))
        }
        out.utterances = result
    }

    /// Word edit distance from `near` to any contiguous span of `far`
    /// (EchoFilter's rule, with the error budget as a parameter).
    private static func isEcho(_ near: [String], of far: [String], errorFraction: Double) -> Bool {
        let budget = near.count < 5 ? 0 : Int(Double(near.count) * errorFraction)
        guard !far.isEmpty, far.count >= near.count - budget else { return false }
        var previous = Array(repeating: 0, count: far.count + 1)
        for (i, word) in near.enumerated() {
            var current = Array(repeating: 0, count: far.count + 1)
            current[0] = i + 1
            for j in 1...far.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1,
                                 previous[j - 1] + (word == far[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous.min()! <= budget
    }

    /// Cut runs of `minCopiedRun` or more words that appear word for word in
    /// the far text out of a sentence (the user's words and the echo landed
    /// in one sentence with no punctuation between them).
    private static func removingCopiedRuns(from sentence: String, far: [String]) -> String {
        var tokens = sentence.split(separator: " ").map(String.init)
        guard tokens.count > minCopiedRun, far.count >= minCopiedRun else { return sentence }
        var changed = false
        while true {
            // Normalized words, each pointing back at the token it came from.
            var words: [String] = [], owner: [Int] = []
            for (i, token) in tokens.enumerated() {
                for w in EchoFilter.words(token) { words.append(w); owner.append(i) }
            }
            guard words.count > minCopiedRun else { break }
            // Longest common run of consecutive words.
            var best = 0, bestEnd = 0
            var previous = Array(repeating: 0, count: far.count + 1)
            for i in 1...words.count {
                var current = Array(repeating: 0, count: far.count + 1)
                for j in 1...far.count where words[i - 1] == far[j - 1] {
                    current[j] = previous[j - 1] + 1
                    if current[j] > best { best = current[j]; bestEnd = i }
                }
                previous = current
            }
            guard best >= minCopiedRun else { break }
            let first = owner[bestEnd - best], last = owner[bestEnd - 1]
            tokens.removeSubrange(first...last)
            changed = true
        }
        return changed ? tokens.joined(separator: " ") : sentence
    }

    // MARK: Sentences split by an interjection

    /// "Them: we looked at the prior firm's" / "You: Yeah." / "Them: work
    /// and it was fine." The first line is not a finished sentence, the same
    /// speaker carries on within moments, and all that sits between is a
    /// word or two from someone else: join the two halves, with the
    /// interjection after them.
    private static func rejoinSplitSentences(_ out: inout Outcome, pinned: Set<UUID>) {
        var list = out.utterances
        var i = 0
        while i < list.count {
            let x = list[i]
            guard !pinned.contains(x.id), !endsSentence(x.text) else { i += 1; continue }
            // The next line from the same speaker, past at most two short
            // lines from others.
            var j = i + 1
            var between = 0
            // Said WHILE x was being spoken. A word or two after x ended is
            // an answer, and belongs between the two lines where it is.
            while j < list.count, list[j].speaker != x.speaker,
                  between < 2, wordCount(list[j].text) <= interjectionWords,
                  list[j].t < x.endT {
                between += 1
                j += 1
            }
            guard between > 0, j < list.count else { i += 1; continue }
            let y = list[j]
            guard y.speaker == x.speaker, !pinned.contains(y.id),
                  y.t - x.endT <= rejoinGap else { i += 1; continue }
            let merged = Utterance(t: x.t, speaker: x.speaker,
                                   text: x.text + " " + y.text, endT: max(x.endT, y.endT))
            list.remove(at: j)
            list[i] = merged
            out.sentencesRejoined += 1
            // Not advanced: the joined line may itself end mid-sentence.
        }
        out.utterances = list
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(separator: " ").count
    }
}
