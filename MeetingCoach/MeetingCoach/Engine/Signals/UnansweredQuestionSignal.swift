import Foundation

/// Signal #9: Fires when the other person asked a question and the user has
/// been talking at length without letting them re-engage.
struct UnansweredQuestionSignal: SignalMonitor {
    let nudgeType: NudgeType = .unansweredQuestion

    /// How many words the user talks after their question before nudging.
    /// (~60 words ≈ 25 seconds of monologue past their question.)
    var wordsBeforeNudge: Int = 60
    /// Minimum seconds between fires.
    var cooldown: TimeInterval = 90

    private var lastFired: TimeInterval = -.infinity
    /// One nudge per question — latch on the Them turn that asked it.
    private var nudgedQuestionIDs: Set<UUID> = []

    mutating func evaluate(_ input: SignalInput) -> Nudge? {
        guard input.speakerLabelsReliable else { return nil }
        guard input.elapsed - lastFired >= cooldown else { return nil }
        let turns = input.turns
        guard turns.count >= 2 else { return nil }

        // Pattern: last turn is You (still talking), the turn before is Them
        // asking a question, and the You turn is long.
        let youTurn = turns[turns.count - 1]
        let themTurn = turns[turns.count - 2]
        guard youTurn.isYou,
              !themTurn.isYou, themTurn.speaker != "Meeting",
              youTurn.wordCount >= wordsBeforeNudge,
              !nudgedQuestionIDs.contains(themTurn.id),
              // The last real question, so "…budget? Just roughly." still counts.
              let question = TextAnalysis.sentences(themTurn.text).last(where: TextAnalysis.substantiveQuestion),
              TextAnalysis.words(question.text).count >= 4,
              !Self.appearsAnswered(question: question.text, response: youTurn.text)
        else { return nil }

        lastFired = input.elapsed
        nudgedQuestionIDs.insert(themTurn.id)
        return Nudge(
            id: UUID(),
            type: .unansweredQuestion,
            text: "Did that answer their question?",
            urgency: .high,
            timestamp: input.elapsed
        )
    }

    /// Length alone says little about whether the answer was useful.
    /// Err on the side of silence for direct, concrete or on-topic replies.
    static func appearsAnswered(question: String, response: String) -> Bool {
        let tokens = TextAnalysis.words(response)
        let direct: Set<String> = ["yes", "no", "yep", "nope", "absolutely", "definitely", "correct"]
        // Only an opening yes/no answers ("There's no simple answer" does not).
        if let first = tokens.first, direct.contains(first) { return true }
        // "may" is usually the modal, not the month.
        if VagueAnswerSignal.hasConcreteAnchor(response.replacingOccurrences(
            of: #"\bmay\b"#, with: "", options: [.regularExpression, .caseInsensitive])) { return true }
        let topic = TextAnalysis.contentWords(question).subtracting([
            "what", "which", "why", "how", "when", "where", "who", "could", "would",
            "should", "does", "did", "about", "tell", "please", "actually", "much", "many"
        ])
        return topic.isEmpty || !topic.isDisjoint(with: TextAnalysis.contentWords(response))
    }

    mutating func reset() {
        lastFired = -.infinity
        nudgedQuestionIDs = []
    }
}
