import XCTest
@testable import OfflineEngineKit

/// The cited overview: grounded context sentences, grouped follow-up work, the overview sentence rules and the
/// check on the overview model's copy edits. Every sentence is synthetic with invented names.
final class MinutesOverviewTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC") ?? .current

    private func checkpoint(turns: [AnalysisTurn], analysis: [LocalAnalysisResult] = []) -> MeetingAnalysisCheckpoint {
        MeetingAnalysisCheckpoint(sourceSignature: "overview-fixture", stage: .completed, turns: turns,
                                  speakers: [], analysis: analysis, analyzedChunks: analysis.count)
    }

    private func turn(_ id: String, _ text: String, at start: Double = 0) -> AnalysisTurn {
        AnalysisTurn(id: id, text: text, start: start, end: start + 1, speaker: nil)
    }

    private func source(_ turn: AnalysisTurn) -> SourceEvidence {
        SourceEvidence(turnID: turn.id, quote: turn.text)
    }

    // MARK: - Context sentences

    private let overviewTurns = [
        "And then we can organically grow it using the shared component library.",
        "Meera has been testing the checkout prototype with early users.",
        "Revenue forecasts depend on the pilot results from two retailers.",
        "Dev, please send the pricing draft by Friday."
    ]
    private let copied = "And then we can organically grow it using the shared component library."
    private let namesMeera = "Meera is running early user trials of the checkout prototype."
    private let good = "Forecasting revenue hinges on how the retailer pilots turn out."

    private func overviewCheckpoint() -> MeetingAnalysisCheckpoint {
        let turns = overviewTurns.enumerated().map { turn("t\($0.offset)", $0.element, at: Double($0.offset * 5)) }
        func point(_ text: String, _ index: Int) -> SupportedPoint {
            SupportedPoint(text: text, evidence: [source(turns[index])])
        }
        let discussion = [point(copied, 0), point(namesMeera, 1), point(good, 2)]
        var saved = checkpoint(turns: turns, analysis: [LocalAnalysisResult(discussion: discussion, decisions: [], tasks: [])])
        saved.rankedOverviewFacts = discussion
        return saved
    }

    func testOverviewKeepsOneCleanContextSentenceAndNamesNobodyWithoutATask() {
        let reduced = MeetingAnalysisReducer.reduce(overviewCheckpoint(), participants: ["Meera", "Dev"])
        let statements = reduced.minutes.summaryStatements.map(\.text)
        let contexts = statements.filter { [copied, namesMeera, good].contains($0) }
        XCTAssertEqual(contexts, [good], "\(statements)")
        for statement in statements {
            XCTAssertNil(MinutesRegex.firstMatch(#"(?i)^(?:and|so|also|but|then)\b"#, in: statement), statement)
            XCTAssertFalse(overviewTurns.contains(statement), "copies the transcript: \(statement)")
        }
        XCTAssertFalse(reduced.executiveSummary.contains("organically"))
        XCTAssertFalse(reduced.executiveSummary.contains("Meera is running"))
        XCTAssertEqual(reduced.minutes.summaryStatements.first { $0.text == good }?.evidence.map(\.turnID), ["t2"])
    }

    func testOverviewIsFullyDeterministicWhenNoContextSentencePasses() {
        var saved = overviewCheckpoint()
        saved.rankedOverviewFacts = nil
        let turns = saved.turns
        let bad = [copied, namesMeera].map { text in
            SupportedPoint(text: text, evidence: [source(turns[0])])
        }
        saved.analysis = [LocalAnalysisResult(discussion: bad, decisions: [], tasks: [])]
        let reduced = MeetingAnalysisReducer.reduce(saved, participants: ["Meera", "Dev"])
        let statements = reduced.minutes.summaryStatements.map(\.text)
        XCTAssertFalse(statements.contains(copied))
        XCTAssertFalse(statements.contains(namesMeera))
        XCTAssertFalse(reduced.executiveSummary.isEmpty)
    }

    func testOverviewSentenceRules() {
        let turns = overviewTurns.enumerated().map { turn("t\($0.offset)", $0.element) }
        let owned = SuggestedTask(title: "Send the pricing draft", category: "Follow-up", owner: "Dev",
                                  deadlineText: nil, priority: nil, evidence: [])
        let names = MinutesBuilder.overviewNames(turns: turns, participants: ["Meera", "Dev"], speakerNames: [:],
                                                 tasks: [owned])
        func usable(_ text: String) -> Bool { MinutesBuilder.isUsableOverviewSentence(text, turns: turns, names: names) }
        XCTAssertTrue(usable(good))
        XCTAssertTrue(usable("Dev owns the vendor pricing follow-up."))
        for opener in ["And", "So", "But", "Also", "Then", "Okay", "Basically", "However", "Right", "Yeah"] {
            XCTAssertFalse(usable("\(opener) the vendor list changed after the pilot."), opener)
            XCTAssertFalse(usable("\(opener.lowercased()) the vendor list changed after the pilot."), opener)
        }
        XCTAssertFalse(usable(copied))
        XCTAssertFalse(usable(namesMeera))
        XCTAssertFalse(usable("Which retailers joined the pilot?"))
        XCTAssertFalse(usable("We need to decide on the vendor list."))
    }

    func testAttendeeNameMatchesOnlyAsACapitalizedWord() {
        let turns = overviewTurns.enumerated().map { turn("t\($0.offset)", $0.element) }
        let names = MinutesBuilder.overviewNames(turns: turns, participants: ["Meera", "Dev", "Mark"],
                                                 speakerNames: [:], tasks: [])
        func usable(_ text: String) -> Bool { MinutesBuilder.isUsableOverviewSentence(text, turns: turns, names: names) }
        XCTAssertTrue(usable("The vendor list will mark a new baseline after the pilot."))
        XCTAssertFalse(usable("The vendor list was raised by Mark after the pilot."))
    }

    func testOverviewSkipsInstructionsRecapsAndClippedFragments() {
        XCTAssertFalse(MeetingAnalysisReducer.isSummaryContext(
            "Basically searching for every layout possible to integrate or making it more better."))
        XCTAssertFalse(MeetingAnalysisReducer.isSummaryContext("So that'll reduce the development curve here."))
        XCTAssertFalse(MeetingAnalysisReducer.isSummaryContext(
            "Also look for some good designs and see your rivals because the layout matters a lot."))
        XCTAssertFalse(MeetingAnalysisReducer.isSummaryContext(
            "So given this, we understand that Ishaan and Tara are working on the sketches."))
        XCTAssertFalse(MeetingAnalysisReducer.isSummaryContext("The vendor list is still being..."))
        XCTAssertFalse(MeetingAnalysisReducer.isSummaryContext("Okay."))
        XCTAssertTrue(MeetingAnalysisReducer.isSummaryContext(
            "The team evaluated interface options to reduce development time."))
    }

    func testOverviewKeepsCitedBlockerWhenRankingIsUnavailable() {
        let agenda = turn("agenda", "First, the rollout.")
        let blocker = turn("blocker", "The rollout is blocked by the vendor audit.", at: 2)
        let point = SupportedPoint(text: "Rollout progress is waiting for the pending vendor audit sign-off.",
                                   evidence: [source(blocker)])
        let invented = "The rollout is blocked by a funding freeze."
        let wrongQuote = SupportedPoint(text: invented, evidence: [SourceEvidence(turnID: blocker.id, quote: invented)])
        var hindi = HindiAnalysis()
        hindi.topics = [HindiTopic(title: "Rollout", evidence: source(agenda))]

        let minutes = MinutesBuilder.build(.init(turns: [agenda, blocker], hindi: hindi, decisions: [],
            discussion: [wrongQuote, point, point], rankedDiscussion: [], openIssues: [], tasks: [], participants: [],
            speakerNames: [:], meetingDate: nil, timeZone: utc))

        let statements = minutes.summaryStatements.filter { $0.text == point.text }
        XCTAssertEqual(statements.count, 1, "\(minutes.summaryStatements.map(\.text))")
        XCTAssertFalse(minutes.executiveSummary.contains(invented))
        XCTAssertEqual(statements.first?.evidence.map(\.turnID), [blocker.id])
        XCTAssertEqual(minutes.executiveSummary, minutes.summaryStatements.map(\.text).joined(separator: " "))
    }

    // MARK: - Grouped follow-up work

    func testOverviewGroupsFollowUpsWithoutOwnersOrDeadlines() {
        let lines = [
            turn("flow", "Ishaan, please refine the checkout flow by Friday.", at: 0),
            turn("designs", "Tara, please review rival app designs.", at: 5),
            turn("proto", "Kabir, please continue the pricing prototype.", at: 10)
        ]
        let tasks = [
            SuggestedTask(title: "Refine the checkout flow", category: "Follow-up", owner: "Ishaan",
                          deadlineText: "by Friday", priority: nil, evidence: [source(lines[0])]),
            SuggestedTask(title: "Review rival app designs", category: "Follow-up", owner: "Tara",
                          deadlineText: nil, priority: nil, evidence: [source(lines[1])]),
            SuggestedTask(title: "Continue the pricing prototype, right", category: "Follow-up", owner: "Kabir",
                          deadlineText: nil, priority: nil, evidence: [source(lines[2])])
        ]
        let minutes = MinutesBuilder.build(.init(turns: lines, hindi: HindiAnalysis(), decisions: [], discussion: [],
            rankedDiscussion: [], openIssues: [], tasks: tasks, participants: ["Ishaan", "Tara", "Kabir"],
            speakerNames: [:], meetingDate: nil, timeZone: utc))

        let expected = "Follow-up work covers refining the checkout flow, reviewing rival app designs and "
            + "continuing the pricing prototype."
        let followUp = minutes.summaryStatements.first { $0.text.hasPrefix("Follow-up work") }
        XCTAssertEqual(followUp?.text, expected, minutes.executiveSummary)
        XCTAssertEqual(Set(followUp?.evidence.map(\.turnID) ?? []), ["flow", "designs", "proto"])
        XCTAssertFalse(minutes.executiveSummary.contains("Ishaan will"))
        XCTAssertFalse(minutes.executiveSummary.contains("by Friday"))
        XCTAssertEqual(minutes.actions.compactMap(\.owner), ["Ishaan", "Tara", "Kabir"])
    }

    func testFollowUpSentenceFallsBackToNextStepsForAnUnknownVerb() {
        XCTAssertEqual(MinutesComposer.followUpSentence(["prepare the agenda", "coordinate with legal"]),
                       "Next steps are to prepare the agenda and coordinate with legal.")
        XCTAssertEqual(MinutesComposer.followUpSentence(["prepare the agenda"]),
                       "Follow-up work covers preparing the agenda.")
        XCTAssertEqual(MinutesComposer.followUpSentence([]), "")
    }

    func testActionTitleDropsSpokenTagQuestions() {
        XCTAssertEqual(MinutesComposer.actionTitle("Compare the vendors, right, which is cheaper"),
                       "Compare the vendors, which is cheaper")
        XCTAssertEqual(MinutesComposer.actionTitle("Send the totals, okay"), "Send the totals")
        XCTAssertEqual(MinutesComposer.actionTitle("Write the brief right away"), "Write the brief right away")
    }

    // MARK: - Overview model copy edits

    func testOverviewCopyEditKeepsMaterialWordsAndEvidence() {
        let quote = "Basically, Ishaan did not approve the 20 proposals."
        let fact = SupportedPoint(text: quote, evidence: [SourceEvidence(turnID: "t1", quote: quote)])
        let accepted = MeetingAnalysisReducer.verifiedOverviewContext("Ishaan did not approve the 20 proposals.", source: fact)
        XCTAssertEqual(accepted?.text, "Ishaan did not approve the 20 proposals.")
        XCTAssertEqual(accepted?.evidence.first?.quote, quote)
        XCTAssertNil(MeetingAnalysisReducer.verifiedOverviewContext("Ishaan did approve the 20 proposals.", source: fact))
        XCTAssertNil(MeetingAnalysisReducer.verifiedOverviewContext("Tara did not approve the 20 proposals.", source: fact))
        XCTAssertNil(MeetingAnalysisReducer.verifiedOverviewContext("Ishaan did not approve the 10 proposals.", source: fact))
        XCTAssertNil(MeetingAnalysisReducer.verifiedOverviewContext(
            "Ishaan did not approve the 20 proposals.\nTara agreed.", source: fact))
    }

    func testDraftedOverviewLineReplacesItsFactOnlyWhenVerified() {
        let spoken = turn("t0", "We got the survey back from all 40 schools, earlier than we planned.")
        let fact = SupportedPoint(text: "Basically, survey responses from 40 schools arrived ahead of schedule.",
                                  evidence: [source(spoken)])
        func reduce(_ line: String) -> ReducedMeetingAnalysis {
            var saved = checkpoint(turns: [spoken], analysis: [LocalAnalysisResult(discussion: [fact], decisions: [], tasks: [])])
            saved.rankedOverviewFacts = [fact]
            saved.draftedOverviewLines = [line]
            return MeetingAnalysisReducer.reduce(saved)
        }
        let edited = "Survey responses from 40 schools arrived ahead of schedule."
        let kept = reduce(edited)
        let statement = kept.minutes.summaryStatements.first { $0.text == edited }
        XCTAssertNotNil(statement, kept.executiveSummary)
        XCTAssertEqual(statement?.evidence.map(\.turnID), ["t0"])

        let changed = reduce("Survey responses from 50 schools arrived ahead of schedule.")
        XCTAssertFalse(changed.executiveSummary.contains("50 schools"), changed.executiveSummary)
        XCTAssertFalse(changed.minutes.summaryStatements.contains { $0.text.contains("50 schools") })
    }

    // MARK: Subjects without an agenda, and requests that hedge

    func testWorkTopicsNameTheSubjectsOfTheWork() {
        let topics = MinutesComposer.workTopics([
            "Do the UI part",
            "Go further on the checkout flow and look for some good designs of rival apps",
            "Continue research and narrow down the buyer segment",
            "Continue with the pilot"
        ])
        XCTAssertEqual(topics, ["UI", "checkout flow", "buyer segment", "pilot"])
    }

    func testSummaryNamesTheSubjectsWhenNoAgendaWasStated() {
        let turns = [
            turn("t0", "Kabir, please take the billing screen.", at: 0),
            turn("t1", "Meera, you continue with the pilot.", at: 5)
        ]
        let reduced = MeetingAnalysisReducer.reduce(checkpoint(turns: turns, analysis: [LocalAnalysisResult(discussion: [], decisions: [], tasks: [])]),
                                                    participants: ["Kabir", "Meera"])
        XCTAssertTrue(reduced.executiveSummary.hasPrefix("Kabir and Meera discussed the billing screen and pilot."),
                      reduced.executiveSummary)
        XCTAssertFalse(reduced.executiveSummary.contains("by "), reduced.executiveSummary)
    }

    func testARequestWithAHedgeIsNotAnOpenIssue() {
        XCTAssertFalse(MeetingAnalysisReducer.isUndecidedSentence("So I want you to find a lighter speech model, if we have one."))
        XCTAssertFalse(MeetingAnalysisReducer.isUndecidedSentence("If you can find a faster parser, maybe for the import step, that would be really appreciated."))
        XCTAssertTrue(MeetingAnalysisReducer.isUndecidedSentence("Should we move the launch to March?"))
        XCTAssertTrue(MeetingAnalysisReducer.isUndecidedSentence("Can you check the venue, since the date is not decided yet?"))

        let turns = [
            turn("t0", "So I want you to find a lighter speech model, if we have one that keeps the accuracy.", at: 0),
            turn("t1", "Whether we ship offline sync this month is not decided.", at: 5)
        ]
        let reduced = MeetingAnalysisReducer.reduce(checkpoint(turns: turns, analysis: [LocalAnalysisResult(discussion: [], decisions: [], tasks: [])]))
        XCTAssertFalse(reduced.openIssues.contains { $0.evidence.contains { $0.turnID == "t0" } }, "\(reduced.openIssues.map(\.text))")
        XCTAssertTrue(reduced.openIssues.contains { $0.evidence.contains { $0.turnID == "t1" } }, "\(reduced.openIssues.map(\.text))")
    }
}
