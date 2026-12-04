import Foundation

/// Checks that catch a voice given the wrong name, and a name to suggest for it.
///
/// A meeting's voices are named by people (Name Speakers, People) or by voice memory, and either can put an existing
/// name on a new voice. Two signs give that away: one person ends up with two voices in the same meeting, and someone
/// is addressed by a different name just before the voice speaks ("Iris, what is that?" followed by the voice's
/// answer). Neither changes anything on its own; the People screen shows them and the person decides.
@MainActor
enum MeetingVoiceChecks {
    /// A person who has more than one voice in this meeting, with the voice that is more likely wrong (fewest lines).
    struct SharedName: Equatable {
        let personID: UUID
        let name: String
        let voiceCount: Int
        let suspect: MeetingVoiceRow
    }

    /// People who own two or more voices in the meeting, most voices first.
    static func sharedNames(in meeting: Meeting, record: MeetingRecordData) -> [SharedName] {
        let voices = MeetingPeopleEditor.voices(in: meeting, record: record)
        let byPerson = Dictionary(grouping: voices.filter { $0.assignedPersonID != nil }, by: { $0.assignedPersonID! })
        return byPerson.compactMap { personID, rows -> SharedName? in
            guard rows.count > 1,
                  let person = meeting.namedAttendees.first(where: { $0.id == personID }),
                  let suspect = rows.min(by: { $0.segmentIDs.count < $1.segmentIDs.count }) else { return nil }
            return SharedName(personID: personID, name: person.name, voiceCount: rows.count, suspect: suspect)
        }
        .sorted { $0.voiceCount != $1.voiceCount ? $0.voiceCount > $1.voiceCount : $0.name < $1.name }
    }

    /// The name someone used to address the speaker right before this voice spoke, when it is not the name the voice
    /// already has. Lines are (voice key, text) in transcript order; `voiceKey` is the key of this voice.
    static func addressedName(voiceKey: String, lines: [(voice: String?, text: String)], currentName: String?) -> String? {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for index in lines.indices.dropFirst() where lines[index].voice == voiceKey {
            let before = lines[index - 1]
            guard before.voice != voiceKey, let name = vocative(in: before.text) else { continue }
            if let currentName, firstName(currentName) == firstName(name) { continue }
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        return order.max { (counts[$0] ?? 0) < (counts[$1] ?? 0) }
    }

    /// Words that start a line with a comma but are not names.
    private static let notNames: Set<String> = [
        "okay", "ok", "so", "yes", "yeah", "no", "well", "also", "now", "then", "right", "sure", "sir", "madam", "maam",
        "and", "but", "basically", "actually", "however", "great", "thanks", "sorry", "hello", "hi", "first", "next"
    ]

    /// "Iris, what is that?" / "How about you, Iris?" / "And Omar, you continue" -> the name.
    static func vocative(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"^(?:(?i:and|so|okay|ok)[,\s]+)?(\p{Lu}[\p{L}'\-]{1,24}),\s"#,
            #"(?i:how about you|what about you|and you),?\s+(\p{Lu}[\p{L}'\-]{1,24})\s*[?.!]?$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  let range = Range(match.range(at: 1), in: trimmed) else { continue }
            let name = String(trimmed[range])
            if !notNames.contains(name.lowercased()) { return name }
        }
        return nil
    }

    /// The suggestion for one voice in a meeting: who was addressed right before it spoke.
    static func suggestedName(for row: MeetingVoiceRow, in meeting: Meeting) -> String? {
        let mine = Set(row.segmentIDs)
        let segments = meeting.orderedTranscriptSegments
        let lines = segments.map { segment -> (voice: String?, text: String) in
            (mine.contains(segment.id) ? row.id : (segment.speaker?.id.uuidString ?? "other"), segment.text)
        }
        let current = row.assignedPersonID.flatMap { id in meeting.namedAttendees.first { $0.id == id }?.name }
        return addressedName(voiceKey: row.id, lines: lines, currentName: current)
    }

    private static func firstName(_ name: String) -> String {
        name.split(separator: " ").first.map { $0.lowercased() } ?? name.lowercased()
    }
}
