import Foundation
import SwiftData
import Observation
import OfflineEngineKit

extension MeetingDetailViewModel {
    public func beginEditingTranscript(segment: TranscriptSegment) {
        isEditingTranscript = true
        editingSegmentText = segment.text
        editingSegmentId = segment.id
        originalSegmentTexts[segment.id] = (segment.text, segment.isEdited)
    }
    
    @discardableResult
    public func saveTranscriptEdit(newText: String) throws -> Bool {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isEditingTranscript = false
            editingSegmentId = nil
            return false
        }
        guard let id = editingSegmentId, let segment = transcriptSegments.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if segment.text != trimmed {
            let previous = (segment.text, segment.isEdited)
            segment.updateText(trimmed)
            do { try modelContext?.save() }
            catch {
                (segment.text, segment.isEdited) = previous
                throw error
            }
        }
        isEditingTranscript = false
        editingSegmentId = nil
        return true
    }
    
    public func cancelTranscriptEdit() {
        isEditingTranscript = false
        editingSegmentId = nil
    }
    
    public func undoTranscriptEdit(segmentId: UUID) {
        if let original = originalSegmentTexts[segmentId],
           let segment = transcriptSegments.first(where: { $0.id == segmentId }) {
            segment.text = original.text
            segment.isEdited = original.isEdited
            modelContext?.saveUserEdit("detail.undoTranscriptEdit")
        }
    }
    
    
    public func openSpeakerReassignment(forSpeakerName: String) {
        speakerToReassign = forSpeakerName
        isShowingSpeakerReassignmentSheet = true
    }
    
    public func cancelSpeakerReassignment() {
        isShowingSpeakerReassignmentSheet = false
    }
    
    public func reassignSpeaker(from oldName: String, to newName: String) {
        let newSpeaker = Speaker(name: newName)
        if let context = modelContext {
            context.insert(newSpeaker)
        }
        for segment in transcriptSegments where segment.speakerName == oldName || segment.speaker?.name == oldName {
            segment.speaker = newSpeaker
            segment.isEdited = true
        }
        modelContext?.saveUserEdit("detail.renameSpeaker")
    }
    
    public func reassignSpeaker(from oldSpeaker: Speaker, to newSpeaker: Speaker) {
        for segment in transcriptSegments where segment.speaker?.id == oldSpeaker.id {
            segment.speaker = newSpeaker
            segment.isEdited = true
        }
        modelContext?.saveUserEdit("detail.reassignSpeaker")
    }
    
    public func reassignSpeaker(segment: TranscriptSegment, newSpeaker: Speaker) throws {
        guard segment.speaker?.id != newSpeaker.id else { return }
        let previous = (segment.speaker, segment.isEdited)
        segment.speaker = newSpeaker
        segment.isEdited = true
        do { try modelContext?.save() }
        catch {
            (segment.speaker, segment.isEdited) = previous
            throw error
        }
    }
    
    public func setTranscriptSegments(_ segments: [TranscriptSegment]) {
        for seg in segments {
            if seg.speaker == nil {
                seg.speaker = Speaker(name: "Speaker 1")
            }
        }
        self.transcriptSegments = segments
        self.meeting?.transcriptSegments = segments
        modelContext?.saveLogged("detail.setTranscriptSegments")
    }
}
