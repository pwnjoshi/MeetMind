import XCTest
@testable import OfflineEngineKit

/// The two model task steps (find task lines, then choose each owner from a fixed name list) and the code checks
/// around them. Every sentence is synthetic with invented names; no recorded meeting text belongs here.
final class TaskFindingTests: XCTestCase {
    // MARK: Helpers

    private func turn(_ id: String, _ text: String, speaker: String? = "S1", at start: Double) -> AnalysisTurn {
        AnalysisTurn(id: id, text: text, start: start, end: start + 4, speaker: speaker)
    }

    private func reduce(_ turns: [AnalysisTurn], findings: [TaskFinding]?, participants: [String] = [],
                        model: LocalAnalysisResult = LocalAnalysisResult(discussion: [], decisions: [], tasks: [])) -> ReducedMeetingAnalysis {
        var checkpoint = MeetingAnalysisCheckpoint(sourceSignature: "task-findings", stage: .completed, turns: turns,
                                                   speakers: [], analysis: [model], analyzedChunks: 1)
        checkpoint.taskFindings = findings
        return MeetingAnalysisReducer.reduce(checkpoint, participants: participants)
    }

    private func describe(_ reduced: ReducedMeetingAnalysis) -> String {
        "tasks=\(reduced.tasks.map { "\($0.owner ?? "-"): \($0.title)" }) open=\(reduced.openIssues.map(\.text))"
    }

    // MARK: Planner

    func testLinesAreExactSentencesAndSkipOneWordReplies() {
        let turns = [turn("t1", "Neha, send the deck today. Okay.", at: 0)]
        let lines = TaskFindingPlanner.lines(turns)
        XCTAssertEqual(lines.map(\.sentence), ["Neha, send the deck today."])
        XCTAssertTrue(lines.allSatisfy { turns[0].text.contains($0.sentence) })
    }

    func testWindowsCoverEveryLineOnceWithinTheBudget() {
        let turns = (0..<30).map { turn("t\($0)", "Line number \($0) talks about the quarterly vendor review in detail.", at: Double($0)) }
        let lines = TaskFindingPlanner.lines(turns)
        let windows = TaskFindingPlanner.windows(lines, speakerNames: [:], maxBytes: 500)
        XCTAssertGreaterThan(windows.count, 1)
        XCTAssertEqual(windows.flatMap { Array($0) }, Array(lines.indices))
    }

    func testCandidateNamesUseAttendeesVoicesAndSpokenNamesButNeverVoiceLabels() {
        let turns = [turn("t1", "Thanks Arjun, that helps.", at: 0), turn("t2", "Neha, can you check it?", at: 5)]
        let names = TaskFindingPlanner.candidateNames(turns: turns, participants: ["Neha Sharma", "S2", "Speaker 3"],
                                                      speakerNames: ["S4": "Ravi"])
        XCTAssertTrue(names.contains("Neha Sharma"), "\(names)")
        XCTAssertTrue(names.contains("Ravi"), "\(names)")
        XCTAssertTrue(names.contains("Arjun"), "\(names)")
        XCTAssertFalse(names.contains("Neha"), "a spoken first name of an attendee is the same person: \(names)")
        XCTAssertFalse(names.contains { SpeakerNameInference.isGenericLabel($0) }, "\(names)")
    }

    func testNamesSpokenWithoutAnAddressBecomeCandidates() {
        let turns = [
            turn("t1", "So, Marco is here, good.", at: 0),
            turn("t2", "And for Selin, I would love if you can redo the pricing page.", at: 5),
            turn("t3", "We checked the Figma site and the Figma plugin today.", at: 10),
            turn("t4", "okay so selin will be doing the vendor review and marco takes the design.", at: 15),
            turn("t5", "Our budget is tight, and for our team that is fine.", at: 20),
            turn("t6", "One was too slow. The third one was the best fit.", at: 25)
        ]
        let names = TaskFindingPlanner.candidateNames(turns: turns, participants: [], speakerNames: [:])
        XCTAssertFalse(names.contains("Our"), "a capitalised everyday word is not a person: \(names)")
        XCTAssertFalse(names.contains("One"), "a number word is not a person: \(names)")
        XCTAssertTrue(names.contains("Marco"), "\(names)")
        XCTAssertTrue(names.contains("Selin"), "\(names)")
        XCTAssertFalse(names.contains("Figma"), "a product named twice but never as a person: \(names)")
    }

    func testReviewGrammarAllowsOnlySafeNamesNullAndKnownKinds() {
        let grammar = TaskFindingPlanner.reviewGrammar(names: ["Arjun", "Bad\"Name"])
        XCTAssertTrue(grammar.contains("\"\\\"Arjun\\\"\""), grammar)
        XCTAssertTrue(grammar.contains("\"null\""), grammar)
        XCTAssertFalse(grammar.contains("Bad"), grammar)
        for kind in TaskLineKind.allCases { XCTAssertTrue(grammar.contains("\\\"\(kind.rawValue)\\\""), kind.rawValue) }
        XCTAssertEqual(grammar.components(separatedBy: "\n").count, 6, "one rule per line, no stray newlines: \(grammar)")
    }

    func testLineVerdictGrammarForcesOneAnswerPerLineInOrder() {
        let grammar = TaskFindingPlanner.lineVerdictGrammar(count: 3)
        let root = grammar.components(separatedBy: "\n")[0]
        XCTAssertTrue(root.contains("\"\\\"L1\\\":\" ws verdict \",\" ws \"\\\"L2\\\":\" ws verdict \",\" ws \"\\\"L3\\\":\" ws verdict"), root)
        XCTAssertFalse(root.contains("L4"), root)
        XCTAssertEqual(grammar.components(separatedBy: "\n").count, 3, grammar)
        XCTAssertGreaterThanOrEqual(TaskFindingPlanner.lineVerdictTokens(count: 30), 30 * 8)
    }

    func testVerifiedOwnerAcceptsOnlyListedNames() {
        XCTAssertEqual(TaskFindingPlanner.verifiedOwner("arjun", names: ["Arjun"]), "Arjun")
        XCTAssertNil(TaskFindingPlanner.verifiedOwner("Mallory", names: ["Arjun"]))
        XCTAssertNil(TaskFindingPlanner.verifiedOwner(nil, names: ["Arjun"]))
    }

    func testMarkedIndicesNeedAnAnswerForEveryLine() {
        XCTAssertEqual(TaskFindingPlanner.markedIndices([false, true, false, true], window: 5..<9), [6, 8])
        XCTAssertNil(TaskFindingPlanner.markedIndices([true, false], window: 5..<9))
    }

    // MARK: Reducer checks on findings

    func testModelOwnerFromTheListBecomesTheTaskOwner() {
        let sentence = "So I want you to shortlist two vendors for the pilot."
        let reduced = reduce([turn("t1", "Thanks Arjun, good update.", at: 0), turn("t2", sentence, at: 5)],
                             findings: [TaskFinding(turnID: "t2", sentence: sentence, title: "Shortlist two vendors for the pilot", owner: "Arjun")],
                             participants: ["Arjun", "Neha"])
        XCTAssertEqual(reduced.tasks.count, 1, describe(reduced))
        XCTAssertEqual(reduced.tasks.first?.owner, "Arjun", describe(reduced))
        XCTAssertTrue(reduced.tasks.first?.title.lowercased().contains("shortlist") == true, describe(reduced))
        XCTAssertEqual(reduced.tasks.first?.evidence.first?.quote, sentence)
    }

    func testOwnerOutsideTheNameListIsDropped() {
        let sentence = "So I want you to shortlist two vendors for the pilot."
        let reduced = reduce([turn("t1", sentence, at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Shortlist two vendors", owner: "Mallory")],
                             participants: ["Arjun"])
        XCTAssertEqual(reduced.tasks.count, 1, describe(reduced))
        XCTAssertNil(reduced.tasks.first?.owner, describe(reduced))
    }

    func testInventedTitleWithoutARuleFallbackIsDropped() {
        let sentence = "So I want you to shortlist two vendors for the pilot."
        let reduced = reduce([turn("t1", sentence, at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Prepare the quarterly budget document", owner: nil)])
        XCTAssertTrue(reduced.tasks.isEmpty, describe(reduced))
    }

    func testFindingWhoseSentenceIsNotInTheTranscriptIsDropped() {
        let reduced = reduce([turn("t1", "We talked about the weather.", at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: "Arjun, book the venue.", title: "Book the venue", owner: "Arjun")],
                             participants: ["Arjun"])
        XCTAssertTrue(reduced.tasks.isEmpty, describe(reduced))
    }

    func testRefusedRequestIsDropped() {
        let sentence = "Arjun, can you book the venue for Friday?"
        let reduced = reduce([turn("t1", sentence, at: 0), turn("t2", "Sorry, I can't.", speaker: "S2", at: 5)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Book the venue", owner: "Arjun")],
                             participants: ["Arjun"])
        XCTAssertTrue(reduced.tasks.isEmpty, describe(reduced))
    }

    func testNameSpokenInTheSentenceBeatsADifferentModelOwner() {
        let sentence = "Neha, you continue with the vendor shortlist."
        let reduced = reduce([turn("t1", sentence, at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Continue with the vendor shortlist", owner: "Arjun")],
                             participants: ["Arjun", "Neha"])
        XCTAssertEqual(reduced.tasks.map(\.owner), ["Neha"], describe(reduced))
    }

    func testLaterSwapReplacesTheEarlierOwner() {
        let turns = [
            turn("t1", "Neha, can you complete the interface redesign?", at: 0),
            turn("t2", "Actually I would rather take the interface work.", speaker: "S2", at: 5),
            turn("t3", "Alright, Arjun will do the interface work.", at: 10),
            turn("t4", "And Neha will handle the model research.", at: 15)
        ]
        let findings = [
            TaskFinding(turnID: "t1", sentence: turns[0].text, title: "Complete the interface redesign", owner: "Neha"),
            TaskFinding(turnID: "t3", sentence: turns[2].text, title: "Do the interface work", owner: "Arjun"),
            TaskFinding(turnID: "t4", sentence: turns[3].text, title: "Handle the model research", owner: "Neha")
        ]
        let reduced = reduce(turns, findings: findings, participants: ["Neha", "Arjun"])
        XCTAssertTrue(reduced.tasks.contains { $0.owner == "Arjun" && $0.title.lowercased().contains("interface") }, describe(reduced))
        XCTAssertTrue(reduced.tasks.contains { $0.owner == "Neha" && $0.title.lowercased().contains("research") }, describe(reduced))
        XCTAssertFalse(reduced.tasks.contains { $0.owner == "Neha" && $0.title.lowercased().contains("interface") }, describe(reduced))
    }

    func testRuleTaskOnTheSameSentenceIsNotDuplicated() {
        let sentence = "Neha, please draft the onboarding email."
        let reduced = reduce([turn("t1", sentence, at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Draft the onboarding email", owner: "Neha")],
                             participants: ["Neha"])
        XCTAssertEqual(reduced.tasks.count, 1, describe(reduced))
    }

    func testRequestThatBecameATaskIsNotAlsoAnOpenIssue() {
        let sentence = "But if you can draft a shorter survey for us, that would be a big help."
        let turns = [turn("t1", "Thanks Arjun, good update.", at: 0), turn("t2", sentence, at: 5)]
        let model = LocalAnalysisResult(discussion: [], decisions: [], tasks: [], openIssues: [
            SupportedPoint(text: "Whether a shorter survey is possible is still open.", evidence: [SourceEvidence(turnID: "t2", quote: sentence)])
        ])
        let reduced = reduce(turns, findings: [TaskFinding(turnID: "t2", sentence: sentence, title: "Draft a shorter survey", owner: "Arjun")],
                             participants: ["Arjun"], model: model)
        XCTAssertEqual(reduced.tasks.map(\.owner), ["Arjun"], describe(reduced))
        XCTAssertFalse(reduced.openIssues.contains { $0.evidence.contains { $0.turnID == "t2" } }, describe(reduced))
    }

    func testTitleWithAnObjectWordNotInTheLineIsDropped() {
        let sentence = "Out of which the second vendor was the best."
        let reduced = reduce([turn("t1", sentence, at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Find the best model", owner: nil)])
        XCTAssertTrue(reduced.tasks.isEmpty, describe(reduced))
    }

    func testNarratedTitleBecomesTheInstruction() {
        XCTAssertEqual(MeetingAnalysisReducer.cleanFindingTitle("Recommend that Maya goes further on the checkout flow", names: ["Maya"]),
                       "Go further on the checkout flow")
        XCTAssertEqual(MeetingAnalysisReducer.cleanFindingTitle("Rahul will be handling the model evaluation", names: ["Rahul"]),
                       "Handle the model evaluation")
        XCTAssertEqual(MeetingAnalysisReducer.cleanFindingTitle("Continue with the vendor shortlist", names: ["Neha"]),
                       "Continue with the vendor shortlist")
    }

    func testShortAcknowledgementIsNotASecondTask() {
        let turns = [turn("t1", "Tara, could you handle the vendor contract?", at: 0),
                     turn("t2", "Yes, I'll take it.", speaker: "S2", at: 5)]
        let findings = [TaskFinding(turnID: "t1", sentence: turns[0].text, title: "Handle the vendor contract", owner: "Tara"),
                        TaskFinding(turnID: "t2", sentence: turns[1].text, title: "Take the vendor contract", owner: "Tara")]
        let reduced = reduce(turns, findings: findings, participants: ["Tara"])
        XCTAssertEqual(reduced.tasks.count, 1, describe(reduced))
        XCTAssertTrue(MeetingAnalysisReducer.isShortAcknowledgement("Haan, bhej dunga."))
        XCTAssertFalse(MeetingAnalysisReducer.isShortAcknowledgement("Yes, please invite them."))
        XCTAssertFalse(MeetingAnalysisReducer.isShortAcknowledgement("Okay, I'll send you the stack traces after lunch."))
    }

    func testOnlyRequestingQuestionsCanBeTasks() {
        XCTAssertTrue(MeetingAnalysisReducer.isNonRequestQuestion("Did everyone see the email from the client?"))
        XCTAssertTrue(MeetingAnalysisReducer.isNonRequestQuestion("Should we also translate the app into Tamil?"))
        XCTAssertFalse(MeetingAnalysisReducer.isNonRequestQuestion("Yusuf, can you update the project plan?"))
        XCTAssertFalse(MeetingAnalysisReducer.isNonRequestQuestion("And Nidhi, you continue with the bug fixes, right?"))
        XCTAssertFalse(MeetingAnalysisReducer.isNonRequestQuestion("Please share the deck."))
        let sentence = "Did everyone see the email from the client?"
        let reduced = reduce([turn("t1", sentence, at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "See the email from the client", owner: nil)])
        XCTAssertTrue(reduced.tasks.isEmpty, describe(reduced))
    }

    func testNameOpeningTheLineIsTheOwner() {
        XCTAssertEqual(MeetingAnalysisReducer.openingName("Yusuf, can you update the plan?", names: ["Simran", "Yusuf"]), "Yusuf")
        XCTAssertEqual(MeetingAnalysisReducer.openingName("And Ben will prepare the checklist.", names: ["Asha", "Ben"]), "Ben")
        XCTAssertNil(MeetingAnalysisReducer.openingName("Share them with Ananya before the review.", names: ["Ananya", "Dev"]))
        let sentence = "Ben, prepare the launch checklist by Wednesday."
        let reduced = reduce([turn("t1", sentence, at: 0)],
                             findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Prepare the launch checklist", owner: "Asha")],
                             participants: ["Asha", "Ben"])
        XCTAssertEqual(reduced.tasks.map(\.owner), ["Ben"], describe(reduced))
    }

    func testTheOnePersonNamedInTheLineIsTheOwner() {
        let names = ["Maya", "Neha", "Dev"]
        XCTAssertEqual(MeetingAnalysisReducer.soleNamedPerson("However, I would recommend that Maya looks at the rival apps.", names: names), "Maya")
        XCTAssertNil(MeetingAnalysisReducer.soleNamedPerson("Share them with Neha before the review.", names: names))
        XCTAssertNil(MeetingAnalysisReducer.soleNamedPerson("Dev, you take the dashboard, and Neha will do the import.", names: names))
        let sentence = "However, I would recommend that Maya looks at the rival apps first."
        let turns = [turn("t1", sentence, at: 0), turn("t2", "And Neha, you continue your survey.", at: 5)]
        let reduced = reduce(turns, findings: [TaskFinding(turnID: "t1", sentence: sentence, title: "Look at the rival apps", owner: "Neha")],
                             participants: names)
        XCTAssertTrue(reduced.tasks.contains { $0.owner == "Maya" && $0.title.lowercased().contains("rival") }, describe(reduced))
    }

    func testTidyTitleRemovesSpokenFiller() {
        XCTAssertEqual(MeetingAnalysisReducer.tidyTaskTitle("Continue focusing more on the models, right, which is more suitable"),
                       "Continue focusing more on the models")
        XCTAssertEqual(MeetingAnalysisReducer.tidyTaskTitle("Continue your research and narrow down your user segment"),
                       "Continue research and narrow down user segment")
        XCTAssertEqual(MeetingAnalysisReducer.tidyTaskTitle("Do the the model finding part whatever we discussed about you"),
                       "Do the model finding part")
    }

    func testSelfReferenceIsNotATask() {
        let tasks = ActionExtractor.tasks(in: [turn("t1", "Okay so I'll tell you.", at: 0)], context: ExtractionContext())
        XCTAssertTrue(tasks.isEmpty, "\(tasks.map(\.title))")
    }

    func testSummarySkipsSpokenFragmentsButKeepsWellFormedSentences() {
        let turns = [turn("t1", "And everything or you I think.", at: 0), turn("t2", "The prototype now opens offline.", at: 5)]
        XCTAssertTrue(MinutesBuilder.isSpokenFragment("So, Arjun is so...", turns: turns))
        XCTAssertTrue(MinutesBuilder.isSpokenFragment("And everything or you I think.", turns: turns))
        XCTAssertFalse(MinutesBuilder.isSpokenFragment("The prototype now opens offline.", turns: turns))
        let spoken = [turn("t3", "Tell me what you all finished this sprint, I need it for the report.", at: 10),
                      turn("t4", "Where the second warehouse keeps its spare parts for the vans.", at: 15)]
        XCTAssertTrue(MinutesBuilder.isSpokenFragment("Tell me what you all finished this sprint, I need it for the report.", turns: spoken))
        XCTAssertTrue(MinutesBuilder.isSpokenFragment("Where the second warehouse keeps its spare parts for the vans.", turns: spoken))
        let verbFirst = [turn("t5", "Was the cheapest supplier for the spare parts order.", at: 20)]
        XCTAssertTrue(MinutesBuilder.isSpokenFragment("Was the cheapest supplier for the spare parts order.", turns: verbFirst))
    }

    // MARK: Pipeline with a scripted model

    func testPipelineRunsBothStepsAndKeepsOnlyListedOwners() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("task-steps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = TaskStepBackend(root: root)
        let pipeline = MeetingAnalysisPipeline(backend: backend, checkpointRoot: root)
        let turns = [
            turn("t0", "Thanks Arjun, that was a useful update.", at: 0),
            turn("t1", "Sure, I compared three vendors this week.", speaker: "S2", at: 5),
            turn("t2", "So I want you to shortlist two vendors for the pilot.", at: 10),
            turn("t3", "Neha, please draft the onboarding email.", at: 15)
        ]
        let checkpoint = try await pipeline.reprocessTranscript(meetingID: UUID(), turns: turns,
            meetingDate: Date(timeIntervalSince1970: 1_700_000_000), timezone: "UTC", model: .fast,
            participants: ["Arjun", "Neha", "Ravi"], agenda: nil)

        let findings = try XCTUnwrap(checkpoint.taskFindings)
        XCTAssertEqual(findings.map(\.turnID), ["t2", "t3"], "the report line was marked in step 1 but rejected in step 2")
        XCTAssertEqual(findings.first?.owner, "Arjun")
        XCTAssertNil(findings.last?.owner, "a name outside the list is never stored")
        let calls = backend.recorder.snapshot()
        XCTAssertFalse(calls.lines.isEmpty)
        XCTAssertTrue(calls.lines.allSatisfy { $0.hasPrefix("[") }, "each line carries its speaker: \(calls.lines)")
        for names in calls.names {
            XCTAssertTrue(Set(["Arjun", "Neha", "Ravi"]).isSubset(of: Set(names)), "\(names)")
            XCTAssertFalse(names.contains { SpeakerNameInference.isGenericLabel($0) }, "\(names)")
        }

        let reduced = MeetingAnalysisReducer.reduce(checkpoint, participants: ["Arjun", "Neha", "Ravi"])
        XCTAssertTrue(reduced.tasks.contains { $0.owner == "Arjun" && $0.title.lowercased().contains("shortlist") }, describe(reduced))
        // The model's owner was rejected, so the rule that hears "Neha, please ..." supplies it.
        XCTAssertTrue(reduced.tasks.contains { $0.owner == "Neha" && $0.title.lowercased().contains("onboarding") }, describe(reduced))
    }

    func testPipelineLeavesFindingsEmptyWhenTheModelCannotAnswer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("task-steps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = TaskStepBackend(root: root, answers: false)
        let pipeline = MeetingAnalysisPipeline(backend: backend, checkpointRoot: root)
        let checkpoint = try await pipeline.reprocessTranscript(meetingID: UUID(),
            turns: [turn("t0", "Neha, please draft the onboarding email.", at: 0)],
            meetingDate: Date(timeIntervalSince1970: 1_700_000_000), timezone: "UTC", model: .fast,
            participants: ["Neha"], agenda: nil)
        XCTAssertNil(checkpoint.taskFindings)
    }
}

private final class TaskStepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var names: [[String]] = []
    func record(lines new: [String]) { lock.lock(); lines += new; lock.unlock() }
    func record(names new: [String]) { lock.lock(); names.append(new); lock.unlock() }
    func snapshot() -> (lines: [String], names: [[String]]) { lock.lock(); defer { lock.unlock() }; return (lines, names) }
}

private final class TaskStepBackend: MeetingAnalysisBackend, @unchecked Sendable {
    let root: URL
    let answers: Bool
    let recorder = TaskStepRecorder()
    init(root: URL, answers: Bool = true) { self.root = root; self.answers = answers }
    func verifiedFolder(_ profile: ModelProfile) async throws -> URL { root }
    func transcribe(audio: URL, folder: URL, languageCode: String?) async throws -> [AnalysisTurn] { [] }
    func diarize(audio: URL, folder: URL) async throws -> [SpeakerSpan] { [] }
    func makeSession(folder: URL, configuration: LocalModelConfiguration) throws -> any MeetingAnalysisSession {
        TaskStepSession(backend: self)
    }
}

private struct TaskStepSession: MeetingAnalysisSession {
    let backend: TaskStepBackend
    var inputTokenLimit: Int { 4_096 }
    func inputTokenCount(turns: [AnalysisTurn], meetingDate: Date, timezone: String, question: String?) throws -> Int {
        turns.reduce(10) { $0 + $1.text.utf8.count }
    }
    func analyze(turns: [AnalysisTurn], meetingDate: Date, timezone: String, question: String?) throws -> LocalAnalysisResult {
        LocalAnalysisResult(discussion: [], decisions: [], tasks: [])
    }
    func markTaskLines(_ lines: [String]) throws -> [Bool]? {
        guard backend.answers else { return nil }
        backend.recorder.record(lines: lines)
        return lines.map { $0.contains("shortlist") || $0.contains("onboarding") || $0.contains("compared") }
    }
    func reviewTaskLine(before: [String], line: String, after: [String], names: [String]) throws -> TaskLineReview? {
        backend.recorder.record(names: names)
        if line.contains("compared") { return TaskLineReview(kind: .report, title: "Compare three vendors", owner: nil) }
        if line.contains("shortlist") {
            return TaskLineReview(kind: .assignment, title: "Shortlist two vendors for the pilot", owner: "Arjun")
        }
        return TaskLineReview(kind: .assignment, title: "Draft the onboarding email", owner: "Mallory")
    }
}
