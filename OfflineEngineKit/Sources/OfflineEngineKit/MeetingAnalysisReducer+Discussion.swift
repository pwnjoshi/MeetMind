import Foundation

/// What may stand as a Discussion point. The minutes model sometimes returns a transcript line instead of a
/// rephrased point: a question, a line that opens by addressing someone, a "Name: ..." quote, or the time of the next
/// meeting (which has its own section). Such lines are speech, not minutes.
extension MeetingAnalysisReducer {
    /// "Lena: the budget is final." -> "The budget is final." A one-word label before a colon is a speaker, not part of
    /// the point.
    static func strippedSpeakerPrefix(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = MinutesRegex.firstMatch(#"^\p{Lu}[\p{L}'\-]{1,20}:\s+"#, in: trimmed) else { return trimmed }
        let rest = String(trimmed.dropFirst(match.count))
        guard rest.split(separator: " ").count >= 3 else { return trimmed }
        return HindiText.capitalizeFirst(rest)
    }

    /// True for a point that is speech rather than minutes.
    static func isDiscussionNoise(_ text: String, turns: [AnalysisTurn]) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed.hasSuffix("?") { return true }
        // "Iris, what is that?" or "Omar, you continue with the prototype." An opener such as "Basically," is not a name.
        if let lead = MinutesRegex.firstMatch(#"^\p{Lu}[\p{L}'\-]{1,20}(?=,\s)"#, in: trimmed) {
            let word = lead.lowercased()
            if !word.hasSuffix("ly"), !sentenceOpeners.contains(word) { return true }
        }
        if MinutesRegex.matches(#"(?i)\bnext meeting\b"#, in: trimmed) { return true }
        if MinutesRegex.matches(#"(?i)^the (?:main |next )?action items? (?:is|are|was|were)\b"#, in: trimmed) {
            return true
        }
        let wordCount = trimmed.split(whereSeparator: { $0.isWhitespace }).count
        return wordCount >= 4 && MinutesBuilder.isSpokenFragment(trimmed, turns: turns)
    }

    /// Capitalized words that open a sentence with a comma without addressing anyone.
    private static let sentenceOpeners: Set<String> = [
        "okay", "ok", "yes", "yeah", "no", "so", "well", "also", "now", "then", "first", "second", "next", "finally",
        "however", "sure", "right", "great", "thanks", "sorry", "hi", "hello", "alright", "again", "today", "meanwhile",
        "overall", "still", "anyway", "besides", "otherwise", "instead", "here", "there", "therefore", "thus", "hence",
        "currently", "initially", "later", "earlier", "tomorrow", "yesterday", "unfortunately", "fortunately"
    ]

    /// An open issue as a subject rather than half a question: "Should we do the processing part or should we do," ->
    /// "Whether to do the processing part." Text that is neither a "Should we ..." question nor cut off is returned
    /// unchanged; nil when nothing meaningful is left.
    static func openQuestionText(_ text: String) -> String? {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = original
        let tail = #"(?i)[,\s]+(?:or|and)\s+(?:should|shall|can|could|will|would|do|does|did|is|are)\s+(?:we|i|you|they)(?:\s+(?:do|go|have|be))?\s*[,.?!]*$"#
        let cutOff = MinutesRegex.matches(tail, in: value)
        if cutOff { value = MinutesRegex.replace(tail, in: value) }
        let lead = MinutesRegex.firstMatch(#"(?i)^(?:should|shall|can|could|do|will)\s+we\s+"#, in: value)
        guard cutOff || lead != nil else { return original }
        if let lead { value = "Whether to " + String(value.dropFirst(lead.count)) }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-.?!"))
        guard value.split(separator: " ").count >= 3 else { return nil }
        return value + "."
    }

    /// A Latin-script task title of one word ("Recommend") is a clipped request with no object.
    static func isClippedTaskTitle(_ title: String) -> Bool {
        guard !HindiText.looksHindi(title) else { return false }
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.count < 2
    }
}
