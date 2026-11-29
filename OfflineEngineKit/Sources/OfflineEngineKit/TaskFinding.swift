import Foundation

/// A task the language model found in two narrow steps:
/// 1. it picks the transcript lines that ask, assign or promise future work and writes a short title;
/// 2. for each line it chooses the responsible person from a fixed list of names (or nobody).
/// Code checks both answers: the line is an exact transcript substring and the owner is on the list.
public struct TaskFinding: Codable, Sendable, Equatable {
    public let turnID: String
    /// Exact substring of the cited turn's text.
    public let sentence: String
    public let title: String
    /// One of the meeting's candidate names, or nil when nobody specific is responsible.
    public let owner: String?

    public init(turnID: String, sentence: String, title: String, owner: String?) {
        self.turnID = turnID; self.sentence = sentence; self.title = title; self.owner = owner
    }
}

/// Step 1 answer for one numbered line.
struct TaskLineSelection: Equatable, Sendable {
    /// Zero-based index into the lines the session was given.
    let line: Int
    let title: String
}

/// Step 2 answer.
enum TaskOwnerChoice: Equatable, Sendable {
    /// The session cannot answer (for example a test double); the step is skipped.
    case unsupported
    case unassigned
    case person(String)
}

/// Pure helpers for the two task steps. No model calls here, so every rule is unit tested.
enum TaskFindingPlanner {
    struct Line: Equatable {
        let turnID: String
        let sentence: String
        let speaker: String?
    }

    /// Lines longer than this are cut in the prompt only; the stored sentence stays whole.
    static let promptLineCharacters = 280
    /// Prompt bytes of lines per step-1 call. The compact model reads 1,280 input tokens including instructions.
    static let windowBytes = 1_700
    static let maxLinesPerWindow = 60
    /// Step-2 calls per meeting are bounded so a long meeting cannot add minutes of model time.
    static let maxFindings = 16
    static let maxNames = 12
    static let contextBefore = 6
    static let contextAfter = 3

    /// Every sentence of every non-empty turn, in order, each an exact substring of its turn.
    static func lines(_ turns: [AnalysisTurn]) -> [Line] {
        var result: [Line] = []
        for (turn, pieces) in zip(turns, ActionExtractor.sentencePieces(turns)) {
            for piece in pieces where piece.split(whereSeparator: { $0.isWhitespace }).count >= 2 {
                guard turn.text.contains(piece) else { continue }
                result.append(Line(turnID: turn.id, sentence: piece, speaker: turn.speaker))
            }
        }
        return result
    }

    /// Consecutive index ranges whose prompt text fits one step-1 call.
    static func windows(_ lines: [Line], speakerNames: [String: String],
                        maxBytes: Int = windowBytes, maxLines: Int = maxLinesPerWindow) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        var bytes = 0
        for index in lines.indices {
            let size = promptText(lines[index], speakerNames: speakerNames).utf8.count + 6
            if index > start, bytes + size > maxBytes || index - start >= maxLines {
                ranges.append(start..<index)
                start = index
                bytes = 0
            }
            bytes += size
        }
        if start < lines.count { ranges.append(start..<lines.count) }
        return ranges
    }

    /// "[Aditya] text" or "[Speaker 2] text", romanized and bounded for the prompt.
    static func promptText(_ line: Line, speakerNames: [String: String]) -> String {
        let text = HindiRomanizer.romanize(line.sentence)
        let bounded = text.count > promptLineCharacters ? String(text.prefix(promptLineCharacters)) + "…" : text
        return "[\(speakerTag(line.speaker, speakerNames: speakerNames))] \(bounded)"
    }

    static func speakerTag(_ label: String?, speakerNames: [String: String]) -> String {
        guard let label, !label.isEmpty else { return "Unknown" }
        if let name = speakerNames[label], !name.isEmpty { return HindiRomanizer.romanize(name) }
        let digits = label.filter(\.isNumber)
        if SpeakerNameInference.isGenericLabel(label), !digits.isEmpty { return "Speaker \(digits)" }
        return label
    }

    /// People who can own a task: named attendees, names the user gave to voices, and names spoken in the
    /// meeting. Generic voice labels never qualify. Order is stable; duplicates differ only in case.
    static func candidateNames(turns: [AnalysisTurn], participants: [String], speakerNames: [String: String]) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isGrammarSafe(name), !SpeakerNameInference.isGenericLabel(name) else { return }
            // A spoken mention that only differs in case or is the first name of an attendee adds nothing.
            let key = name.lowercased()
            if seen.contains(key) { return }
            if names.contains(where: { $0.lowercased().split(separator: " ").first.map(String.init) == key }) { return }
            seen.insert(key)
            names.append(name)
        }
        participants.forEach(add)
        speakerNames.values.sorted().forEach(add)
        for mention in NameMentions.scan(turns) {
            let latin = HindiText.containsDevanagari(mention.name) ? HindiRomanizer.romanize(mention.name) : mention.name
            add(latin.prefix(1).uppercased() + String(latin.dropFirst()))
        }
        return Array(names.prefix(maxNames))
    }

    /// Names go into a grammar string literal, so only letters (any script), marks, spaces, apostrophes,
    /// hyphens and dots are allowed.
    static func isGrammarSafe(_ name: String) -> Bool {
        guard (2...40).contains(name.count) else { return false }
        let allowed = CharacterSet.letters.union(.nonBaseCharacters).union(CharacterSet(charactersIn: " '-."))
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
            && name.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    /// Grammar that lets the model write only one of `names` or null.
    static func ownerGrammar(names: [String]) -> String {
        let options = (names.filter(isGrammarSafe).map { "\"\\\"\($0)\\\"\"" } + ["\"null\""]).joined(separator: " | ")
        return """
        root ::= "{" ws "\\"owner\\":" ws owner ws "}"
        owner ::= \(options)
        ws ::= [ \\t\\n\\r]*
        """
    }

    /// The canonical candidate for a model answer, or nil when it is not one of the names.
    static func verifiedOwner(_ raw: String?, names: [String]) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return names.first { $0.compare(raw, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// Lines around `index` for the owner step: who was addressed and who spoke last decide what "you" means.
    static func ownerContext(_ lines: [Line], index: Int, speakerNames: [String: String])
        -> (before: [String], line: String, after: [String]) {
        let before = lines[max(0, index - contextBefore)..<index].map { promptText($0, speakerNames: speakerNames) }
        let afterEnd = min(lines.count, index + 1 + contextAfter)
        let after = lines[(index + 1)..<afterEnd].map { promptText($0, speakerNames: speakerNames) }
        return (before, promptText(lines[index], speakerNames: speakerNames), after)
    }

    /// Turns step-1 answers into findings without owners. Out-of-range lines, empty titles and repeats are dropped.
    static func selections(_ answers: [TaskLineSelection], window: Range<Int>, lines: [Line]) -> [(index: Int, title: String)] {
        var seen = Set<Int>()
        var result: [(Int, String)] = []
        for answer in answers {
            let index = window.lowerBound + answer.line
            let title = answer.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard window.contains(index), !title.isEmpty, seen.insert(index).inserted else { continue }
            result.append((index, title))
        }
        return result.map { (index: $0.0, title: $0.1) }
    }
}
