import Foundation

/// One matched transcript moment from a saved session.
struct TranscriptHit: Identifiable, Sendable {
    let id = UUID()
    let file: URL
    let sessionTitle: String
    let timestamp: String   // call-relative "mm:ss" from the saved line
    let speaker: String     // "You" / "Them" / recognizer label
    let text: String        // the spoken line (bullet and stamp stripped)
}

/// Case-insensitive full-text search over saved sessions in
/// AppSupport.sessionsDir. Foundation-only on purpose: the MCP server
/// target compiles this exact file standalone, so in-app search and agent
/// search can never drift.
enum TranscriptSearch {
    static let didChangeTitle = Notification.Name("MeetMouse.meetingTitleDidChange")
    /// A file the app treats as a saved session: the current
    /// "yyyy-MM-ddTHH-mm[_title[_participants]].md" shape or the legacy
    /// "session_yyyy-MM-dd_HH-mm.md" one (pre-0.21 files are never renamed).
    static func isSessionFilename(_ name: String) -> Bool {
        guard name.hasSuffix(".md") else { return false }
        if name.hasPrefix("session_") { return true }
        return sessionDate(fromStem: String(name.dropLast(3))) != nil
    }

    /// Canonical session date, parsed from either filename generation.
    /// The date lives in the filename on purpose — it's the sort key, and
    /// it survives every in-place rewrite (rename, review, checkbox).
    static func sessionDate(for file: URL) -> Date? {
        sessionDate(fromStem: file.deletingPathExtension().lastPathComponent)
    }

    static func sessionDate(fromStem stem: String) -> Date? {
        if stem.hasPrefix("session_") {
            return legacyStampFormatter.date(
                from: String(stem.dropFirst("session_".count).prefix(16)))
        }
        return stampFormatter.date(from: String(stem.prefix(16)))
    }

    nonisolated(unsafe) private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm"
        return f
    }()
    nonisolated(unsafe) private static let legacyStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm"
        return f
    }()

    /// Saved sessions, newest first by the filename's date stamp. A plain
    /// name sort no longer works — "session_…" and "2026-…" names coexist
    /// in a migrated folder.
    static func sessionFiles(in dir: URL = AppSupport.sessionsDir) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        let dated = items
            .filter { isSessionFilename($0.lastPathComponent) }
            .map { url in (url: url, date: sessionDate(for: url) ?? Date.distantPast) }
        return dated
            .sorted { a, b in
                if a.date != b.date { return a.date > b.date }
                return a.url.lastPathComponent > b.url.lastPathComponent
            }
            .map(\.url)
    }

    /// "2026-07-20T14-32_roadmap.md" → "Jul 20, 2:32 PM". The raw
    /// "2026-07-20 14:32" fallback read like a filename in the sessions
    /// list (Noah, 2026-08-04); every consumer is a display surface.
    static func title(for file: URL) -> String {
        guard let date = sessionDate(for: file) else {
            return file.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "session_", with: "")
                .replacingOccurrences(of: "_", with: " ")
        }
        let out = DateFormatter()
        out.dateFormat = "MMM d, h:mm a"
        return out.string(from: date)
    }

    /// "2026-07-20T14-32_roadmap.md" → "Jul 20" — the compact date shown
    /// next to a session's title. Nil when the filename isn't date-stamped.
    static func shortDate(for file: URL) -> String? {
        guard let date = sessionDate(for: file) else { return nil }
        let out = DateFormatter()
        out.dateFormat = "MMM d"
        return out.string(from: date)
    }

    /// User-facing title: the "**Title:** …" header line when present
    /// (person · subject, written at save time or via rename), else the
    /// filename date.
    static func displayTitle(for file: URL) -> String {
        headerTitle(at: file) ?? title(for: file)
    }

    /// Parse the "**Title:** …" line from a session file's header block
    /// (stops at the first "## " section — the title never lives past it).
    static func headerTitle(in content: String) -> String? {
        for line in content.components(separatedBy: "\n").prefix(16) {
            if line.hasPrefix("**Title:**") {
                let t = line.dropFirst("**Title:**".count)
                    .trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : t
            }
            if line.hasPrefix("## ") { break }
        }
        return nil
    }

    static func headerTitle(at file: URL) -> String? {
        headerTitle(in: headerBlock(of: file) ?? "")
    }

    /// The start of a file, enough to hold its header: titles are read for
    /// every saved meeting at once, and transcripts run to hundreds of KB.
    private static func headerBlock(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while let more = try? handle.read(upToCount: 8_192), !more.isEmpty {
            data.append(more)
            // Lossy: the chunk can end inside a character. Only whole lines
            // count, so a cut title is never returned.
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n").dropLast()
            if lines.count >= 16 || lines.contains(where: { $0.hasPrefix("## ") }) {
                return lines.joined(separator: "\n")
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Everyday conversation words that carry no topic. Aggressive on
    /// purpose — a wrong topic word in a title is worse than a shorter title.
    /// Internal (not private): MeetingAsk reuses it to pick the content
    /// words of a question for retrieval.
    static let titleStopWords: Set<String> = [
        "that", "this", "with", "have", "just", "like", "know", "think",
        "going", "really", "actually", "right", "yeah", "okay", "want",
        "need", "well", "good", "great", "time", "meeting", "thing",
        "things", "stuff", "kind", "sort", "maybe", "probably", "gonna",
        "little", "mean", "look", "guys", "cool", "sure", "thanks", "thank",
        "there", "here", "what", "when", "where", "which", "would", "could",
        "should", "will", "been", "being", "were", "them", "they", "their",
        "your", "yours", "from", "into", "about", "because", "then", "than",
        "some", "something", "someone", "anything", "everything", "other",
        "over", "back", "down", "much", "more", "most", "very", "also",
        "make", "makes", "made", "making", "take", "takes", "took", "come",
        "comes", "came", "week", "today", "tomorrow", "said", "says", "tell",
        "talk", "talking", "point", "does", "doesn", "didn", "don", "isn",
        "aren", "wasn", "won", "can", "cant", "couldn", "wouldn", "shouldn",
        "haven", "hasn", "hadn", "getting", "gets", "give", "gives", "still",
        "even", "only", "work", "works", "working", "people", "person",
        "first", "last", "next", "years", "year", "months", "month", "days",
        "hours", "hour", "minutes", "minute", "questions", "question",
        // Generic gerunds and comparatives — verbs about talking, never
        // the topic being talked about.
        "these", "those", "doing", "done", "going", "being", "saying",
        "seeing", "getting", "making", "taking", "coming", "looking",
        "talking", "thinking", "trying", "tried", "using", "having",
        "putting", "trying", "better", "best", "worse", "easier", "harder",
        "bigger", "smaller", "plus", "whatever", "whether", "every",
        "always", "never", "though", "anyway", "basically", "literally",
        "honestly", "obviously", "different", "important", "interesting",
        "definitely", "totally", "exactly", "somebody", "everybody",
        "anybody", "nothing", "nobody", "somewhere", "pretty", "kinda",
        "sorta", "wanna", "lets", "feel", "feels", "felt", "guess", "else",
        "start", "started", "starting", "stop", "stopped", "ways", "says",
        "yeah", "yes", "okay", "sense", "whole", "half", "part", "parts",
        "least", "less", "lots", "many", "real", "true", "wrong", "long",
        "short", "high", "higher", "lower", "another", "again", "around",
        "through", "before", "after", "while", "during", "without",
    ]

    /// Capitalized tokens that are never names: function words ASR
    /// capitalizes at clause starts, calendar words, interjections, and
    /// product names common in this corpus.
    private static let nameBlocklist: Set<String> = [
        "and", "but", "because", "since", "while", "what", "when", "where",
        "which", "who", "whom", "how", "why", "you", "your", "they", "them",
        "their", "she", "him", "her", "his", "hers", "its", "was", "were",
        "are", "is", "the", "for", "with", "from", "then", "than", "that",
        "this", "these", "those", "there", "here", "not", "now", "just",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
        "sunday", "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
        "okay", "yeah", "yes", "no", "alright", "sorry", "cool", "right",
        "gotcha", "awesome", "thanks", "thank", "hey", "hi", "hello", "bye",
        "guys", "everyone", "team", "man", "dude", "buddy", "god", "wow",
        "morning", "afternoon", "tonight", "today", "tomorrow", "yesterday",
        "zoom", "google", "slack", "notion", "apple", "amazon", "meet",
        "chat", "gmail", "claude", "chatgpt", "ollama", "anthropic",
    ]

    /// Best guess at who the meeting was with: capitalized mid-utterance
    /// tokens scored across the transcript, vocatives ("Hey Dana",
    /// "…, Sean?") weighted 3×. Nil below a small floor — no name beats a
    /// wrong name. Heuristic by design; rename always overrides.
    static func chattedWithName(in content: String) -> String? {
        let greetings: Set<String> = ["hey", "hi", "hello", "thanks",
                                      "morning", "afternoon", "welcome"]
        var scores: [String: Int] = [:]
        for rawLine in content.split(separator: "\n") {
            guard let line = parseTranscriptLine(String(rawLine)) else { continue }
            let tokens = line.text.split(separator: " ")
            for (i, tok) in tokens.enumerated() {
                // Sentence-start capitals are noise, not names.
                guard i > 0 else { continue }
                let t = tok.trimmingCharacters(in: CharacterSet(charactersIn: ",.!?;:'\""))
                guard (3...12).contains(t.count),
                      let first = t.first, first.isUppercase,
                      t.dropFirst().allSatisfy({ $0.isLowercase && $0.isLetter })
                else { continue }
                let lower = t.lowercased()
                guard !nameBlocklist.contains(lower), !titleStopWords.contains(lower)
                else { continue }
                let prev = String(tokens[i - 1])
                let vocative = greetings.contains(
                    prev.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.!?;:")))
                    || (prev.hasSuffix(",")
                        && (tok.hasSuffix(".") || tok.hasSuffix("?") || tok.hasSuffix("!")
                            || i == tokens.count - 1))
                scores[t, default: 0] += vocative ? 3 : 1
            }
        }
        let best = scores.max {
            $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key
        }
        guard let best, best.value >= 4 else { return nil }
        return best.key
    }

    /// Deterministic title suggestion for a session that has no header
    /// title: the person the meeting was with (when one is detectable) plus
    /// the most-discussed topic words, e.g. "Dana · pricing & renewal".
    /// Nil when the transcript is too thin to name honestly (the date is
    /// better than a made-up title).
    static func suggestedTitle(in content: String) -> String? {
        var counts: [String: Int] = [:]
        var order: [String: Int] = [:]   // first-seen order for stable ties
        var lineCount = 0
        for rawLine in content.split(separator: "\n") {
            guard let line = parseTranscriptLine(String(rawLine)) else { continue }
            lineCount += 1
            for raw in line.text.split(whereSeparator: { !$0.isLetter }) {
                let word = raw.lowercased()
                guard word.count >= 4, !titleStopWords.contains(word) else { continue }
                counts[word, default: 0] += 1
                if order[word] == nil { order[word] = lineCount }
            }
        }
        // A topic must recur to count — 3 mentions minimum, scaled up for
        // long sessions so one anecdote can't name the meeting.
        let minCount = max(3, lineCount / 150)
        let name = chattedWithName(in: content)
        var words = Array(
            counts.filter { $0.value >= minCount }
                .sorted {
                    $0.value != $1.value ? $0.value > $1.value
                        : order[$0.key, default: .max] < order[$1.key, default: .max]
                }
                // With a name the topics are a subtitle — two is plenty.
                .prefix(name == nil ? 3 : 2)
                .map(\.key)
        )
        if let name {
            guard !words.isEmpty else { return name }
            return "\(name) · \(words.joined(separator: " & "))"
        }
        guard !words.isEmpty else { return nil }
        words[0] = words[0].prefix(1).uppercased() + words[0].dropFirst()
        switch words.count {
        case 1: return words[0]
        case 2: return "\(words[0]) & \(words[1])"
        default: return "\(words[0]), \(words[1]) & \(words[2])"
        }
    }

    /// A Title line exists at all — even an empty one. An empty line is the
    /// "user cleared the title, show the date" sentinel: removing the line
    /// instead would make the sidebar's auto-titler re-suggest a topic
    /// title on the next reload, silently undoing the clear.
    static func hasTitleLine(in content: String) -> Bool {
        for line in content.components(separatedBy: "\n").prefix(16) {
            if line.hasPrefix("**Title:**") { return true }
            if line.hasPrefix("## ") { break }
        }
        return false
    }

    // Keep the old heuristic unchanged ONLY to recognize titles written by
    // older versions. Changing its output would strand those titles forever.
    private static let generatedTitlePrefix = "<!-- meetmouse-generated-title: "

    /// Upgrade automatic titles; preserve explicit names and cleared titles.
    static func adoptGeneratedTitle(_ title: String, for file: URL) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.contains("\n"), !cleaned.contains("\r"),
              let content = try? String(contentsOf: file, encoding: .utf8) else { return }
        guard !content.components(separatedBy: "\n").prefix(16).contains("<!-- meetmouse-title: manual -->") else { return }
        if let current = headerTitle(in: content) {
            let marker = generatedTitlePrefix + current + " -->"
            let isGenerated = content.components(separatedBy: "\n").prefix(16).contains(marker)
            // Old equal-frequency topics came from Dictionary iteration, so
            // their ordering can change between launches. Compare topic sets
            // but keep the inferred participant portion exact.
            func legacyParts(_ value: String) -> [String] {
                let parts = value.components(separatedBy: " · ")
                let topics = (parts.last ?? "").components(separatedBy: CharacterSet(charactersIn: ",&"))
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.sorted()
                return [parts.count > 1 ? parts[0] : ""] + topics
            }
            let isLegacy = suggestedTitle(in: content).map { legacyParts(current) == legacyParts($0) } ?? false
            guard isGenerated || isLegacy else { return }
        } else if hasTitleLine(in: content) {
            return
        }
        setTitle(cleaned, for: file, generated: true)
    }

    static func setTitle(_ title: String, for file: URL, generated: Bool = false) {
        guard let content = try? String(contentsOf: file, encoding: .utf8) else { return }
        var lines = content.components(separatedBy: "\n")
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // A manual rename (including clear) removes automatic provenance.
        lines.removeAll { $0.hasPrefix(generatedTitlePrefix) || $0 == "<!-- meetmouse-title: manual -->" }
        if let i = lines.firstIndex(where: { $0.hasPrefix("**Title:**") }) {
            // Cleared: keep a bare "**Title:**" marker (see hasTitleLine).
            lines[i] = cleaned.isEmpty ? "**Title:**" : "**Title:** \(cleaned)"
        } else if !cleaned.isEmpty {
            let insertAt = lines.firstIndex(where: { $0.hasPrefix("# ") })
                .map { lines.index(after: $0) } ?? 0
            lines.insert("**Title:** \(cleaned)", at: insertAt)
        }
        if let i = lines.firstIndex(where: { $0.hasPrefix("**Title:**") }) {
            lines.insert(generated ? generatedTitlePrefix + cleaned + " -->"
                         : "<!-- meetmouse-title: manual -->", at: i + 1)
        }
        do {
            try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        } catch { return }

        // Keep the metadata sidecar's title in step — external AI tools
        // read it instead of the markdown header. (The index.jsonl line is
        // append-only history and stays as written.)
        let sidecar = file.deletingPathExtension().appendingPathExtension("json")
        if let data = try? Data(contentsOf: sidecar),
           var dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if cleaned.isEmpty {
                dict.removeValue(forKey: "title")
            } else {
                dict["title"] = cleaned
            }
            if let out = try? JSONSerialization.data(withJSONObject: dict,
                                                     options: [.prettyPrinted, .sortedKeys]) {
                try? out.write(to: sidecar)
            }
        }
        NotificationCenter.default.post(name: didChangeTitle, object: file)
    }

    /// The words of a query, for all-words matching and highlighting.
    /// Whitespace-split on purpose — no stemming, no stopword removal:
    /// every word the user typed must count, or "no results" becomes a lie.
    static func queryTokens(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// All-words match: every query token appears somewhere in the text
    /// (case/diacritic-insensitive, any order). One token behaves exactly
    /// like the old substring search; "JR creative daily" now finds a line
    /// no matter how the words were ordered when spoken.
    static func matchesAllTokens(_ text: String, tokens: [String]) -> Bool {
        !tokens.isEmpty && tokens.allSatisfy {
            text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// Search the spoken lines of every saved session. Matches only against
    /// what was said — headers and stats would make every query noisy.
    /// Multi-word queries match lines containing ALL words, in any order.
    /// Queries under 2 characters return nothing (too noisy to be useful).
    static func search(_ query: String,
                       in dir: URL = AppSupport.sessionsDir,
                       maxPerSession: Int = 8,
                       limit: Int = 60) -> [TranscriptHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        let tokens = queryTokens(q)

        var hits: [TranscriptHit] = []
        for file in sessionFiles(in: dir) {
            guard hits.count < limit,
                  let content = try? String(contentsOf: file, encoding: .utf8)
            else { continue }
            let sessionTitle = headerTitle(in: content) ?? title(for: file)
            var inSession = 0
            // A title match surfaces the session even when the words were
            // never spoken — meeting names ("Cal · tidy & affiliate",
            // "Weekly Sync") are how people remember sessions, and titles
            // aren't transcript lines so the loop below can't see them.
            if matchesAllTokens(sessionTitle, tokens: tokens) {
                hits.append(TranscriptHit(file: file, sessionTitle: sessionTitle,
                                          timestamp: "", speaker: "",
                                          text: sessionTitle))
                inSession += 1
            }
            for rawLine in content.split(separator: "\n") {
                guard inSession < maxPerSession, hits.count < limit else { break }
                guard let line = parseTranscriptLine(String(rawLine)),
                      matchesAllTokens(line.text, tokens: tokens)
                else { continue }
                hits.append(TranscriptHit(file: file, sessionTitle: sessionTitle,
                                          timestamp: line.stamp, speaker: line.speaker,
                                          text: line.text))
                inSession += 1
            }
        }
        return hits
    }

    /// Saved transcript lines look like "- [12:41] You: we should ship it".
    /// Anything else (headers, stats, nudge lists) parses to nil.
    static func parseTranscriptLine(_ line: String) -> (stamp: String, speaker: String, text: String)? {
        guard line.hasPrefix("- ["), let close = line.firstIndex(of: "]") else { return nil }
        let stamp = String(line[line.index(line.startIndex, offsetBy: 3)..<close])
        let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let speaker = String(rest[..<colon])
        let text = String(rest[rest.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !speaker.isEmpty, speaker.count < 40 else { return nil }
        return (stamp, speaker, text)
    }
}
