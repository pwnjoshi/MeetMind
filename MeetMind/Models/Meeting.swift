import Foundation
import SwiftData
import OfflineEngineKit
import CryptoKit

// MARK: - Meeting Status
public enum MeetingStatus: String, Codable, CaseIterable, Sendable {
    case scheduled = "scheduled"
    case recording = "recording"
    case processing = "processing"
    case completed = "completed"
    case archived = "archived"
    
    public var displayName: String {
        switch self {
        case .scheduled: return "Scheduled"
        case .recording: return "Recording"
        case .processing: return "Processing"
        case .completed: return "Completed"
        case .archived: return "Archived"
        }
    }
    
    public var badgeColorHex: String {
        switch self {
        case .scheduled: return "#3B82F6"  // Live Blue
        case .recording: return "#EF4444"  // Coral Red
        case .processing: return "#F59E0B" // Warm Amber
        case .completed: return "#10B981"  // Mint Green
        case .archived: return "#6B7280"   // Neutral Slate
        }
    }
    
    public var iconName: String {
        switch self {
        case .scheduled: return "calendar"
        case .recording: return "record.circle.fill"
        case .processing: return "gearshape.arrow.triangle.2.circlepath"
        case .completed: return "checkmark.circle.fill"
        case .archived: return "archivebox.fill"
        }
    }
    
    /// State machine transition invariants (validates scenario S24)
    public func canTransition(to next: MeetingStatus) -> Bool {
        switch (self, next) {
        case (.scheduled, .recording), (.scheduled, .processing), (.scheduled, .archived):
            return true
        case (.recording, .processing), (.recording, .scheduled):
            return true
        case (.processing, .completed), (.processing, .recording):
            return true
        case (.completed, .archived):
            return true
        case (.archived, .completed):
            return true
        default:
            return self == next
        }
    }
}

public struct MeetingTaskSuggestion: Identifiable {
    public let id: String
    public let task: SuggestedTask
}

extension Meeting {
    public var offlineAnalysis: MeetingAnalysisCheckpoint? {
        guard let data = offlineAnalysisData else { return nil }
        return try? JSONDecoder().decode(MeetingAnalysisCheckpoint.self, from: data)
    }

    public var reviewedTaskIDs: Set<String> {
        get {
            guard let data = reviewedTaskIDsData else { return [] }
            return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
        }
        set { reviewedTaskIDsData = try? JSONEncoder().encode(newValue) }
    }

    public var pendingTaskSuggestions: [MeetingTaskSuggestion] {
        guard let result = offlineAnalysis else { return [] }
        var seen = reviewedTaskIDs
        return result.analysis.flatMap(\.tasks).compactMap { task in
            // Chunk overlap may produce the same task with a different quote.
            // Review identity is independent of its category/priority/evidence.
            let identity = [task.title, task.owner ?? ""].map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }.joined(separator: "\u{0}")
            let data = Data(identity.utf8)
            let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard seen.insert(id).inserted,
                  !actionItems.contains(where: { $0.sourceSuggestionID == id }) else { return nil }
            return MeetingTaskSuggestion(id: id, task: task)
        }
    }

    @MainActor
    public func reviewTask(_ suggestion: MeetingTaskSuggestion, title: String, owner: String,
                           category: String, priority: String, dueDate: Date?,
                           accept: Bool, context: ModelContext) throws {
        guard pendingTaskSuggestions.contains(where: { $0.id == suggestion.id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accept || !trimmed.isEmpty else { throw MeetingError.emptyTitle }
        guard !accept || (["Follow-up", "Research", "Create/Update", "Review/Approve", "Coordination", "Other"].contains(category)
            && (priority.isEmpty || ActionPriority(rawValue: priority) != nil)) else {
            throw OfflineError.unavailable("Choose a valid category and priority before confirming the task.")
        }
        let previousIDs = reviewedTaskIDsData
        var inserted: ActionItem?
        var newSpeaker: Speaker?
        if accept {
            let name = owner.trimmingCharacters(in: .whitespacesAndNewlines)
            let speaker: Speaker?
            if name.isEmpty { speaker = nil }
            else if let existing = participants.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { speaker = existing }
            else if let known = MeetingPeopleEditor.knownSpeaker(named: name, context: context) { speaker = known }
            else {
                let created = Speaker(name: name)
                context.insert(created)
                newSpeaker = created
                speaker = created
            }
            let evidence = suggestion.task.evidence.map { source in
                let turn = offlineAnalysis?.turns.first { $0.id == source.turnID }
                let seconds = Int(turn?.start ?? 0)
                return String(format: "[%02d:%02d] ", seconds / 60, seconds % 60) + source.quote
            }.joined(separator: "\n")
            let item = ActionItem(title: trimmed, taskDescription: evidence,
                priority: ActionPriority(rawValue: priority) ?? .medium, dueDate: dueDate,
                assignee: speaker, meeting: self)
            item.priorityRaw = priority
            item.category = category
            item.sourceEvidence = evidence
            item.sourceSuggestionID = suggestion.id
            context.insert(item)
            addActionItem(item)
            inserted = item
        }
        var reviewed = reviewedTaskIDs
        reviewed.insert(suggestion.id)
        reviewedTaskIDs = reviewed
        do { try context.save() }
        catch {
            reviewedTaskIDsData = previousIDs
            if let inserted {
                actionItems.removeAll { $0.id == inserted.id }
                context.delete(inserted)
            }
            if let newSpeaker { context.delete(newSpeaker) }
            throw error
        }
    }
}

// MARK: - Meeting Error
public enum MeetingError: LocalizedError, Sendable, Equatable {
    case invalidStateTransition(from: MeetingStatus, to: MeetingStatus)
    case meetingNotFound
    case emptyTitle
    case invalidDuration
    
    public var errorDescription: String? {
        switch self {
        case .invalidStateTransition(let from, let to):
            return String(localized: "Cannot transition meeting status from \(from.displayName) to \(to.displayName).")
        case .meetingNotFound:
            return String(localized: "Meeting not found.")
        case .emptyTitle:
            return String(localized: "Meeting title cannot be empty.")
        case .invalidDuration:
            return String(localized: "Meeting duration must be positive.")
        }
    }
}

// MARK: - Audio Quality
public enum AudioQuality: String, Codable, CaseIterable, Sendable {
    case standard = "standard" // 64 kbps AAC mono, 44.1 kHz
    case high = "high"         // 128 kbps AAC stereo/mono, 44.1 kHz
    
    public static let standard64k: AudioQuality = .standard
    public static let high128k: AudioQuality = .high
    
    public var displayName: String {
        switch self {
        case .standard: return "Standard (64 kbps)"
        case .high: return "High Fidelity (128 kbps)"
        }
    }
    
    public var bitRate: Int {
        switch self {
        case .standard: return 64_000
        case .high: return 128_000
        }
    }
    
    public var sampleRate: Double {
        switch self {
        case .standard: return 44_100.0
        case .high: return 44_100.0
        }
    }
    
    public var fileExtension: String { "m4a" }
    
    public var storageEstimatePerHour: String {
        switch self {
        case .standard: return "~28 MB / hour"
        case .high: return "~57 MB / hour"
        }
    }
}

// MARK: - Meeting SwiftData Entity
@Model
public final class Meeting: Identifiable {
    @Attribute(.unique) public var id: UUID
    public var title: String
    public var createdAt: Date
    public var scheduledStartTime: Date?
    public var duration: TimeInterval
    public var statusRaw: String
    public var audioFileURL: URL?
    public var audioRelativePath: String?
    public var audioQualityRaw: String
    public var isFavorite: Bool
    public var templateName: String?
    /// Stable local series identity, independent of display titles and templates.
    public var seriesID: UUID?
    public var seriesName: String?
    /// Additive optional storage preserves existing installations during migration.
    public var offlineAnalysisData: Data?
    public var reviewedTaskIDsData: Data?
    public var analysisState: String?
    public var minutesNeedFinalization: Bool?
    public var agendaText: String?
    public var absentParticipantIDs: [UUID]?
    public var analysisTimezone: String?
    
    // Relationships
    @Relationship(deleteRule: .nullify, inverse: \Folder.meetings)
    public var folder: Folder?
    
    @Relationship(deleteRule: .nullify, inverse: \Tag.meetings)
    public var tags: [Tag]
    
    /// Finalized live recognition retained as comparison evidence for this recording.
    /// The saved transcript and its edits are stored separately.
    public var liveCaptionEvidenceData: Data? = nil

    @Relationship(deleteRule: .cascade, inverse: \TranscriptSegment.meeting)
    public var transcriptSegments: [TranscriptSegment]
    
    @Relationship(deleteRule: .cascade, inverse: \Summary.meeting)
    public var summary: Summary?
    
    @Relationship(deleteRule: .cascade, inverse: \ActionItem.meeting)
    public var actionItems: [ActionItem]
    
    @Relationship(deleteRule: .cascade, inverse: \Note.meeting)
    public var notes: [Note]
    
    @Relationship(deleteRule: .nullify, inverse: \Speaker.meetings)
    public var participants: [Speaker]
    
    // Enum accessors
    public var status: MeetingStatus {
        get { MeetingStatus(rawValue: statusRaw) ?? .scheduled }
        set { statusRaw = newValue.rawValue }
    }
    
    public var audioQuality: AudioQuality {
        get { AudioQuality(rawValue: audioQualityRaw) ?? .standard }
        set { audioQualityRaw = newValue.rawValue }
    }
    
    public var isStarred: Bool {
        get { isFavorite }
        set { isFavorite = newValue }
    }
    
    public var speakers: [Speaker] {
        get { participants }
        set { participants = newValue }
    }
    
    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        scheduledStartTime: Date? = nil,
        duration: TimeInterval = 0,
        status: MeetingStatus = .scheduled,
        audioFileURL: URL? = nil,
        audioQuality: AudioQuality = .standard,
        isFavorite: Bool = false,
        templateName: String? = nil,
        folder: Folder? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.scheduledStartTime = scheduledStartTime
        self.duration = duration
        self.statusRaw = status.rawValue
        self.audioFileURL = audioFileURL
        self.audioRelativePath = Self.relativeAudioPath(for: audioFileURL)
        self.audioQualityRaw = audioQuality.rawValue
        self.isFavorite = isFavorite
        self.templateName = templateName
        self.folder = folder
        self.tags = []
        self.transcriptSegments = []
        self.summary = nil
        self.actionItems = []
        self.notes = []
        self.participants = []
    }
    
    // Helper Methods & Computed Properties
    public var formattedDuration: String {
        let totalSeconds = Int(duration)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%02d:%02d", minutes, seconds)
        }
    }
    
    private static let cachedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
    
    public var formattedDate: String {
        let date = scheduledStartTime ?? createdAt
        return Self.cachedDateFormatter.string(from: date)
    }
    
    private static let figmaDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMMM · h:mm a"
        return formatter
    }()
    
    public var figmaFormattedSubtitle: String {
        let date = scheduledStartTime ?? createdAt
        let dateStr = Self.figmaDateFormatter.string(from: date)
        if status == .scheduled && templateName?.contains("Series") == true {
            return "Next: \(dateStr)"
        }
        return dateStr
    }
    
    public var figmaBadgeText: String {
        if status == .processing {
            switch analysisState {
            case "speakerReview": return "Needs speaker review"
            case "transcription": return "Creating transcript"
            case "speakers": return "Identifying speakers"
            case "analysis": return "Generating minutes"
            case "paused": return "Processing paused"
            case "failed": return "Processing needs attention"
            default: return "Processing"
            }
        }
        if status == .completed {
            if minutesNeedFinalization == true { return "Minutes ready for review" }
            if summary == nil, audioFileURL != nil { return "Minutes pending" }
            return "Finalized"
        }
        if let templateName = templateName, !templateName.isEmpty {
            return templateName
        }
        if status == .scheduled {
            return "Scheduled"
        } else {
            return status.displayName
        }
    }
    
    public var figmaBadgeColorHex: String {
        if status == .completed {
            return "#0068D9"
        } else {
            return "#5F636B"
        }
    }
    
    public var fullTranscriptText: String {
        orderedTranscriptSegments
            .map { segment in
                let speakerName = Speaker.displayName(of: segment.speaker)
                return "[\(segment.formattedStartTime)] \(speakerName): \(segment.text)"
            }
            .joined(separator: "\n")
    }

    public var orderedTranscriptSegments: [TranscriptSegment] {
        transcriptSegments.enumerated().sorted { left, right in
            if left.element.startTime != right.element.startTime {
                return left.element.startTime < right.element.startTime
            }
            let lhs = left.element.sequenceIndex ?? left.offset
            let rhs = right.element.sequenceIndex ?? right.offset
            return lhs == rhs ? left.offset < right.offset : lhs < rhs
        }.map(\.element)
    }
    
    public var pendingActionItemsCount: Int {
        actionItems.filter { !$0.isCompleted }.count
    }
    
    public var completedActionItemsCount: Int {
        actionItems.filter { $0.isCompleted }.count
    }
    
    public var hasAudio: Bool {
        audioFileURL != nil
    }

    /// Keep the original URL for compatibility, but locate saved recordings
    /// relative to today's sandbox after an app update relocates its container.
    public var resolvedAudioFileURL: URL? {
        guard let stored = audioFileURL, stored.isFileURL else { return nil }
        if FileManager.default.fileExists(atPath: stored.path) { return stored }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        func relocated(_ relative: String) -> URL? {
            guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
            let root = documents.standardizedFileURL.resolvingSymlinksInPath()
            let candidate = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
            guard candidate.path.hasPrefix(root.path + "/"),
                  FileManager.default.fileExists(atPath: candidate.path) else { return nil }
            return candidate
        }
        if let relative = audioRelativePath, stored.path.hasSuffix("/" + relative),
           let current = relocated(relative) { return current }
        // Recover legacy iOS app-container URLs, never unrelated provider URLs.
        if stored.path.contains("/Containers/Data/Application/"),
           let marker = stored.path.range(of: "/Documents/", options: .backwards),
           let current = relocated(String(stored.path[marker.upperBound...])) { return current }
        // The caller/AVFoundation still reports genuinely missing files normally.
        return stored
    }

    public func setAudioFileURL(_ url: URL?) {
        audioFileURL = url
        audioRelativePath = Self.relativeAudioPath(for: url)
    }

    private static func relativeAudioPath(for url: URL?) -> String? {
        guard let url, url.isFileURL else { return nil }
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(root) else { return nil }
        return String(path.dropFirst(root.count))
    }
    
    public var namedAttendees: [Speaker] {
        participants.filter { $0.name != $0.recordingVoiceLabel }
    }

    public func addParticipant(_ speaker: Speaker) {
        if !participants.contains(where: { $0.id == speaker.id }) {
            participants.append(speaker)
        }
    }
    
    public func removeParticipant(_ speaker: Speaker) {
        participants.removeAll { $0.id == speaker.id }
    }
    
    public func toggleFavorite() {
        isFavorite.toggle()
    }
    
    public func canTransition(to next: MeetingStatus) -> Bool {
        status.canTransition(to: next)
    }
    
    public func transition(to next: MeetingStatus) throws {
        guard canTransition(to: next) else {
            throw MeetingError.invalidStateTransition(from: status, to: next)
        }
        status = next
    }
    
    public func addTranscriptSegment(_ segment: TranscriptSegment) {
        segment.meeting = self
        transcriptSegments.append(segment)
    }
    
    public func addActionItem(_ item: ActionItem) {
        item.meeting = self
        actionItems.append(item)
    }
    
    public func addNote(_ note: Note) {
        note.meeting = self
        notes.append(note)
    }
}
