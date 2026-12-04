import XCTest
@testable import OfflineEngineKit

/// The summary pass (a paragraph written from checked facts) and the rule fixes around the template overview and
/// the Discussion list. Every sentence is synthetic with invented names.
final class MinutesSummaryWriterTests: XCTestCase {
    private let facts = SummaryFacts(people: ["Lena", "Omar"], topics: ["Launch date"], discussion: [],
                                     decisions: ["Launch on 20 November."], followUp: ["Omar will send the agenda"],
                                     open: ["Marketing budget"])

    private func turn(_ id: String, _ text: String, at start: Double = 0) -> AnalysisTurn {
        AnalysisTurn(id: id, text: text, start: start, end: start + 1, speaker: nil)
    }

    // MARK: - Checking the written paragraph

    func testASupportedParagraphIsKeptAsWritten() {
        let draft = "Lena and Omar discussed the launch date. They decided to launch on 20 November. "
            + "Omar will send the agenda. The marketing budget remains open."
        XCTAssertEqual(MinutesSummaryWriter.verify(draft, facts: facts, turns: []), draft)
    }

    func testSentencesThatAddFactsOrGuessPronounsAreDropped() {
        let draft = "Lena and Omar discussed the launch date. They decided to launch on 21 November. "
            + "Omar will send his agenda. Priya will review the budget. The marketing budget remains open."
        XCTAssertEqual(MinutesSummaryWriter.verify(draft, facts: facts, turns: []),
                       "Lena and Omar discussed the launch date. The marketing budget remains open.")
    }

    func testAnUnsupportedOpeningSentenceKeepsTheTemplateOverview() {
        let draft = "Lena and Priya discussed the launch date. Omar will send the agenda."
        XCTAssertNil(MinutesSummaryWriter.verify(draft, facts: facts, turns: []))
    }

    func testNoDecisionIsClaimedWhenNoneWasMade() {
        let noDecisions = SummaryFacts(people: ["Sara", "Dev"], followUp: ["Sara will book the hall", "Dev will send the invitations"])
        let draft = "Sara and Dev discussed the workshop and the hall. The team agreed to proceed with the workshop. "
            + "Sara will book the hall, and Dev will send the invitations. The meeting did not leave any open items."
        XCTAssertEqual(MinutesSummaryWriter.verify(draft, facts: noDecisions, turns: []),
                       "Sara and Dev discussed the workshop and the hall. "
                       + "Sara will book the hall, and Dev will send the invitations.")
    }

    func testFillerIsDroppedAndANegatedDecisionIsNotAClaim() {
        let sparse = SummaryFacts(people: ["Lena", "Omar"], discussion: ["The team reviewed the onboarding flow."],
                                  followUp: ["Lena will look for good designs", "Omar will continue the research"],
                                  open: ["Whether to do the processing part"])
        let draft = "The meeting covered the onboarding flow. "
            + "Follow-up actions were assigned to each individual, with the goal of completing the necessary tasks. "
            + "Lena will look for good designs, and Omar will continue the research. "
            + "The meeting did not resolve whether to do the processing part."
        XCTAssertEqual(MinutesSummaryWriter.verify(draft, facts: sparse, turns: []),
                       "The meeting covered the onboarding flow. Lena will look for good designs, and Omar will continue "
                       + "the research. The meeting did not resolve whether to do the processing part.")
        // Filler next to names still says who does what, so it stays.
        XCTAssertTrue(MinutesSummaryWriter.isSupported("The specific tasks went to Lena and Omar.", facts: sparse, turns: []))
    }

    func testTalkAboutTheMinutesAndRepeatsAreDropped() {
        let actions = SummaryFacts(people: ["Sara", "Dev"], topics: ["Workshop"],
                                   followUp: ["Sara will book the hall", "Dev will send the invitations"])
        let draft = "The meeting covered the workshop. Sara was asked to book the hall, and Dev to send the invitations. "
            + "The action items were assigned to Sara and Dev. "
            + "Follow-up work includes Sara booking the hall and Dev sending the invitations."
        XCTAssertEqual(MinutesSummaryWriter.verify(draft, facts: actions, turns: []),
                       "The meeting covered the workshop. Sara was asked to book the hall, and Dev to send the invitations.")
    }

    func testASentenceCopiedFromTheTranscriptIsDropped() {
        let turns = [turn("t0", "Omar will send the agenda to everyone before lunch.")]
        let draft = "Lena and Omar discussed the launch date. Omar will send the agenda to everyone before lunch."
        XCTAssertEqual(MinutesSummaryWriter.verify(draft, facts: facts, turns: turns),
                       "Lena and Omar discussed the launch date.")
    }

    func testSentencesSplitOnFullStopsButNotDecimals() {
        XCTAssertEqual(MinutesSummaryWriter.split("Release 2.4 is late. It ships after the fix."),
                       ["Release 2.4 is late.", "It ships after the fix."])
    }

    func testFactsJSONLeavesOutEmptyListsAndKeepsReadingOrder() throws {
        let small = SummaryFacts(people: ["Lena"], followUp: ["Lena will draft the plan"])
        XCTAssertEqual(try small.json(), #"{"people":["Lena"],"followUp":["Lena will draft the plan"]}"#)
        XCTAssertTrue(SummaryFacts(people: ["Lena"], open: ["Budget"]).isThin)
        XCTAssertFalse(small.isThin)
    }

    // MARK: - The reducer uses a checked paragraph, or keeps the template

    private func workCheckpoint(summary: String?) -> MeetingAnalysisCheckpoint {
        let turns = [
            turn("t0", "Kabir, please take the billing screen.", at: 0),
            turn("t1", "Meera, you continue with the pilot.", at: 5)
        ]
        var saved = MeetingAnalysisCheckpoint(sourceSignature: "summary-fixture", stage: .completed, turns: turns,
                                              speakers: [], analysis: [LocalAnalysisResult(discussion: [], decisions: [], tasks: [])],
                                              analyzedChunks: 1)
        saved.writtenSummary = summary
        return saved
    }

    func testTheReducerUsesACheckedParagraph() {
        let written = "Kabir and Meera discussed the billing screen and the pilot. "
            + "Kabir will take the billing screen, and Meera will continue with the pilot."
        let reduced = MeetingAnalysisReducer.reduce(workCheckpoint(summary: written), participants: ["Kabir", "Meera"])
        XCTAssertEqual(reduced.executiveSummary, written)
        XCTAssertEqual(reduced.minutes.executiveSummary, written)
        XCTAssertEqual(reduced.minutes.summaryStatements.map(\.text), [written])
        XCTAssertFalse(reduced.minutes.summaryStatements.first?.evidence.isEmpty ?? true)
    }

    func testTheReducerKeepsTheTemplateWhenTheParagraphIsUnsupported() {
        let written = "Kabir and Meera decided to move the launch to 12 March."
        let reduced = MeetingAnalysisReducer.reduce(workCheckpoint(summary: written), participants: ["Kabir", "Meera"])
        XCTAssertTrue(reduced.executiveSummary.hasPrefix("Kabir and Meera discussed the billing screen and pilot."),
                      reduced.executiveSummary)
    }

    // MARK: - Pipeline

    func testThePipelineWritesTheSummaryFromTheFacts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("summary-pass-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = SummaryPassBackend(root: root)
        let pipeline = MeetingAnalysisPipeline(backend: backend, checkpointRoot: root)
        let checkpoint = try await pipeline.reprocessTranscript(meetingID: UUID(), turns: workCheckpoint(summary: nil).turns,
            meetingDate: Date(timeIntervalSince1970: 1_700_000_000), timezone: "UTC", model: .fast,
            participants: ["Kabir", "Meera"], agenda: nil)

        XCTAssertEqual(checkpoint.writtenSummary, SummaryPassSession.reply)
        let sent = try XCTUnwrap(backend.recorder.facts)
        XCTAssertEqual(sent.people, ["Kabir", "Meera"])
        XCTAssertTrue(sent.followUp.contains { $0.hasPrefix("Kabir will ") }, "\(sent.followUp)")
        XCTAssertFalse(try sent.json().contains("please"), "the model reads facts, never the transcript")
    }

    // MARK: - Rule fixes in the template overview and Discussion

    func testATrailingCommaDoesNotBecomeCommaFullStop() {
        XCTAssertEqual(MeetingAnalysisReducer.polished("Should we do the processing part or should we do,"),
                       "Should we do the processing part or should we do.")
    }

    func testMeetingTalkIsNotAnOverviewSentence() {
        let names = MinutesBuilder.OverviewNames()
        XCTAssertFalse(MinutesBuilder.isUsableOverviewSentence("We should focus on the technical side of the app.",
                                                               turns: [], names: names))
        XCTAssertFalse(MinutesBuilder.isUsableOverviewSentence("The action item is to grow the app.", turns: [], names: names))
    }

    func testAVerbOnlyTitleNamesNoSubjectAndArticlesFitEachTopic() {
        XCTAssertEqual(MinutesComposer.workTopics(["Recommend", "Look for some good designs",
                                                   "Continue focusing more on the models"]),
                       ["good designs", "models"])
        XCTAssertEqual(MinutesComposer.withArticle("user flow"), "the user flow")
        XCTAssertEqual(MinutesComposer.withArticle("good designs"), "good designs")
        XCTAssertEqual(MinutesComposer.withArticle("UI"), "UI")
        XCTAssertEqual(MinutesComposer.executiveSummary(names: ["Lena", "Omar"], topics: ["the user flow", "good designs"],
                                                        decisionPhrases: [], tasks: [], openSubjects: [],
                                                        sharedArticle: false),
                       "Lena and Omar discussed the user flow and good designs.")
    }

    func testDiscussionKeepsPointsAndDropsSpeech() {
        XCTAssertTrue(MeetingAnalysisReducer.isDiscussionNoise("Iris, what is that?", turns: []))
        XCTAssertTrue(MeetingAnalysisReducer.isDiscussionNoise("Omar, you continue with the prototype.", turns: []))
        XCTAssertTrue(MeetingAnalysisReducer.isDiscussionNoise("We will meet again at the next meeting on Monday.", turns: []))
        XCTAssertTrue(MeetingAnalysisReducer.isDiscussionNoise("The action item is to grow the app.", turns: []))
        XCTAssertFalse(MeetingAnalysisReducer.isDiscussionNoise("The pilot moved to two more schools.", turns: []))
        XCTAssertFalse(MeetingAnalysisReducer.isDiscussionNoise("Basically, survey responses from 40 schools arrived early.",
                                                                turns: []))
        XCTAssertEqual(MeetingAnalysisReducer.strippedSpeakerPrefix("Lena: the budget is final now"),
                       "The budget is final now")
        XCTAssertEqual(MeetingAnalysisReducer.strippedSpeakerPrefix("Note: final"), "Note: final")
    }

    func testAOneWordTaskTitleIsClipped() {
        XCTAssertTrue(MeetingAnalysisReducer.isClippedTaskTitle("Recommend"))
        XCTAssertFalse(MeetingAnalysisReducer.isClippedTaskTitle("Send the deck"))
    }
}

private final class SummaryPassRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SummaryFacts?
    var facts: SummaryFacts? { lock.lock(); defer { lock.unlock() }; return stored }
    func record(_ facts: SummaryFacts) { lock.lock(); stored = facts; lock.unlock() }
}

private final class SummaryPassBackend: MeetingAnalysisBackend, @unchecked Sendable {
    let root: URL
    let recorder = SummaryPassRecorder()
    init(root: URL) { self.root = root }
    func verifiedFolder(_ profile: ModelProfile) async throws -> URL { root }
    func transcribe(audio: URL, folder: URL, languageCode: String?) async throws -> [AnalysisTurn] { [] }
    func diarize(audio: URL, folder: URL) async throws -> [SpeakerSpan] { [] }
    func makeSession(folder: URL, configuration: LocalModelConfiguration) throws -> any MeetingAnalysisSession {
        SummaryPassSession(recorder: recorder)
    }
}

private struct SummaryPassSession: MeetingAnalysisSession {
    static let reply = "Kabir and Meera discussed the billing screen and the pilot."
    let recorder: SummaryPassRecorder
    var inputTokenLimit: Int { 4_096 }
    func inputTokenCount(turns: [AnalysisTurn], meetingDate: Date, timezone: String, question: String?) throws -> Int {
        turns.reduce(10) { $0 + $1.text.utf8.count }
    }
    func analyze(turns: [AnalysisTurn], meetingDate: Date, timezone: String, question: String?) throws -> LocalAnalysisResult {
        LocalAnalysisResult(discussion: [], decisions: [], tasks: [])
    }
    func writeSummary(_ facts: SummaryFacts) throws -> String? {
        recorder.record(facts)
        return Self.reply
    }
}
