import XCTest
@testable import OfflineEngineKit

/// The discussion pass (minutes-style points written from the transcript and checked against the lines they cite) and
/// the open-question rewrite. Every line is synthetic with invented names.
final class MinutesDiscussionWriterTests: XCTestCase {
    private func turn(_ id: String, _ text: String, speaker: String? = nil, at start: Double = 0) -> AnalysisTurn {
        AnalysisTurn(id: id, text: text, start: start, end: start + 1, speaker: speaker)
    }

    // MARK: - Checking a written point

    func testAGroundedRewriteIsKept() {
        XCTAssertTrue(MinutesDiscussionWriter.isSupported(
            "Omar mentioned that the early adopters are gardeners and small clubs who share plots.",
            sources: ["Right now we are thinking of gardeners and small clubs who share their plots."],
            speakers: ["Omar"], people: ["Lena", "Omar"]))
        XCTAssertTrue(MinutesDiscussionWriter.isSupported(
            "Meera compared the fees of Stripe and the other vendor's 2.9 percent.",
            sources: ["Stripe charges 2 percent, the other vendor charges 2.9 percent."],
            speakers: ["Meera"], people: ["Meera"]))
    }

    func testPointsThatAttributeAddOrBelongElsewhereAreDropped() {
        let source = ["Where there are more frequent hand-offs, the timing of the reminders matters more."]
        // Lena did not speak the cited line and is not named in it.
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("Lena noted that timing matters more with frequent hand-offs.",
                                                           sources: source, speakers: ["Omar"], people: ["Lena", "Omar"]))
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("Omar noted that timing matters 30 percent more.",
                                                           sources: source, speakers: ["Omar"], people: ["Omar"]))
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("Omar said his reminders need better timing with frequent hand-offs.",
                                                           sources: source, speakers: ["Omar"], people: ["Omar"]))
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("Omar decided that timing matters more with frequent hand-offs.",
                                                           sources: source, speakers: ["Omar"], people: ["Omar"]))
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("Tara asked Ishaan to check the crash logs today.",
                                                           sources: ["Ishaan, can you check the crash logs today?"],
                                                           speakers: ["Tara"], people: ["Tara", "Ishaan"]))
        let advice = ["Omar, focus more on plant photos that are clear and sharp for the guide."]
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("Omar was advised to focus more on clear and sharp plant photos.",
                                                           sources: advice, speakers: ["Lena"], people: ["Lena", "Omar"]))
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("Omar should focus more on clear and sharp plant photos.",
                                                           sources: advice, speakers: ["Lena"], people: ["Lena", "Omar"]))
        XCTAssertFalse(MinutesDiscussionWriter.isSupported(source[0], sources: source, speakers: ["Omar"], people: ["Omar"]),
                       "a line repeated as it was spoken is speech, not a point")
        XCTAssertFalse(MinutesDiscussionWriter.isSupported("We should look at the timing of the reminders with frequent hand-offs.",
                                                           sources: source, speakers: ["Omar"], people: ["Omar"]))
    }

    func testWindowsKeepOrderAndPromptLinesNameTheSpeaker() {
        let lines = (1...70).map { MinutesDiscussionWriter.Line(turnID: "t\($0)", speaker: $0 == 1 ? "Lena" : nil,
                                                                text: "Line number \($0) about the pilot schools.") }
        let windows = MinutesDiscussionWriter.windows(lines)
        XCTAssertEqual(windows.flatMap { $0 }.map(\.turnID), lines.map(\.turnID))
        XCTAssertTrue(windows.allSatisfy { $0.count <= MinutesDiscussionWriter.maxLinesPerWindow })
        let prompt = MinutesDiscussionWriter.promptLines(Array(lines.prefix(2)))
        XCTAssertEqual(prompt, ["L1 [Lena] Line number 1 about the pilot schools.",
                                "L2 [Speaker] Line number 2 about the pilot schools."])
    }

    func testAnswerLinesMapToWholeOriginalTurns() {
        let turns = [turn("a", "The lease starts on 1 March.", speaker: "S1"),
                     turn("b", "The furniture budget is 2 lakh rupees.", speaker: "S2")]
        let window = turns.map { MinutesDiscussionWriter.Line(turnID: $0.id, speaker: nil, text: $0.text) }
        let points = MinutesDiscussionWriter.points(
            from: [("The office lease was reported to start on 1 March.", [1]), ("Out of range.", [9])],
            window: window, originals: Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0) }))
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.evidence.map(\.turnID), ["a"])
        XCTAssertEqual(points.first?.evidence.map(\.quote), ["The lease starts on 1 March."])
    }

    // MARK: - The reducer lists checked points first

    func testTheReducerListsCheckedPointsFirstAndDropsTheRest() {
        let turns = [
            turn("t0", "Right now we are thinking of gardeners and small clubs who share their plots.", speaker: "S1"),
            turn("t1", "I tested two map styles last week, the simpler one is faster but less detailed.", speaker: "S2", at: 5)
        ]
        var saved = MeetingAnalysisCheckpoint(sourceSignature: "discussion-fixture", stage: .completed, turns: turns,
                                              speakers: [], analysis: [LocalAnalysisResult(discussion: [], decisions: [], tasks: [])],
                                              analyzedChunks: 1)
        saved.writtenDiscussion = [
            SupportedPoint(text: "The early adopters under consideration were gardeners and small clubs who share plots.",
                           evidence: [SourceEvidence(turnID: "t0", quote: turns[0].text)]),
            SupportedPoint(text: "Two map styles were tested, and the simpler one was faster but less detailed.",
                           evidence: [SourceEvidence(turnID: "t1", quote: turns[1].text)]),
            SupportedPoint(text: "The team decided to use the simpler map style.",
                           evidence: [SourceEvidence(turnID: "t1", quote: turns[1].text)])
        ]
        let reduced = MeetingAnalysisReducer.reduce(saved)
        XCTAssertEqual(reduced.discussion.map(\.text), [
            "The early adopters under consideration were gardeners and small clubs who share plots.",
            "Two map styles were tested, and the simpler one was faster but less detailed."
        ])
    }

    // MARK: - Fallback points

    func testInstructionsAndFragmentsAreNotDiscussionPoints() {
        XCTAssertTrue(MeetingAnalysisReducer.isInstructionOrFragment("Carry on with the prototype."))
        XCTAssertTrue(MeetingAnalysisReducer.isInstructionOrFragment("Mixed teams such as volunteers sharing tasks."))
        XCTAssertTrue(MeetingAnalysisReducer.isInstructionOrFragment("Closer review to check the speed of the tool."))
        XCTAssertFalse(MeetingAnalysisReducer.isInstructionOrFragment("The pilot moved to two more schools."))
        XCTAssertFalse(MeetingAnalysisReducer.isInstructionOrFragment("Stripe has lower fees than the other vendor."))
        XCTAssertFalse(MeetingAnalysisReducer.isInstructionOrFragment("The team reviewed the watering rota."))
    }

    func testFirstPersonPlansAreWrittenForTheTeam() {
        XCTAssertEqual(MeetingAnalysisReducer.teamVoice("We should focus on the offline map for the app."),
                       "The team should focus on the offline map for the app.")
        XCTAssertEqual(MeetingAnalysisReducer.teamVoice("we need to test on older phones."),
                       "The team needs to test on older phones.")
        XCTAssertEqual(MeetingAnalysisReducer.teamVoice("The budget is final."), "The budget is final.")
    }

    // MARK: - Open questions

    func testOpenQuestionsBecomeSubjects() {
        XCTAssertEqual(MeetingAnalysisReducer.openQuestionText("Should we run the sync step now or should we do,"),
                       "Whether to run the sync step now.")
        XCTAssertEqual(MeetingAnalysisReducer.openQuestionText("Should we move the launch to March?"),
                       "Whether to move the launch to March.")
        XCTAssertNil(MeetingAnalysisReducer.openQuestionText("Should we, or should we do"))
        XCTAssertEqual(MeetingAnalysisReducer.openQuestionText("The marketing budget is still open."),
                       "The marketing budget is still open.")
    }
}
