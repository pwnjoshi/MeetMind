import XCTest
@testable import OfflineEngineKit

/// Who owns a task the meeting lead hands out. The model tends to name the speaker of an instruction as its owner, and
/// the speech recogniser can split one request across two lines. Invented names and wording only.
final class TaskOwnerSpeakerTests: XCTestCase {
    private func turn(_ id: String, _ text: String, at start: Double) -> AnalysisTurn {
        AnalysisTurn(id: id, text: text, start: start, end: start + 2, speaker: "S1")
    }

    func testTheLeadGivingAnInstructionIsNotItsOwnerAndASplitRequestKeepsItsOwner() {
        let turns = [
            turn("t1", "However, I would recommend that Iris goes further on the signup screen.", at: 0),
            turn("t2", "and looks for some sample layouts from similar apps.", at: 3),
            turn("t3", "Also check the pricing pages of similar apps.", at: 6),
            turn("t4", "I will draft the summary for the team.", at: 9)
        ]
        // The model named the speaker, Lena, for every line.
        let findings = [
            TaskFinding(turnID: "t1", sentence: turns[0].text, title: "recommend", owner: "Lena"),
            TaskFinding(turnID: "t2", sentence: turns[1].text, title: "look for some sample layouts", owner: "Lena"),
            TaskFinding(turnID: "t3", sentence: turns[2].text, title: "check the pricing pages of similar apps", owner: "Lena"),
            TaskFinding(turnID: "t4", sentence: turns[3].text, title: "draft the summary for the team", owner: "Lena")
        ]
        let tasks = MeetingAnalysisReducer.tasksFromFindings(findings, turns: turns, floor: [],
                                                             owners: ["Lena", "Iris", "Omar"],
                                                             speakerNames: ["S1": "Lena"],
                                                             confirmedSpeakerNames: ["S1": "Lena"])
        let byTurn = Dictionary(uniqueKeysWithValues: tasks.compactMap { task in
            task.evidence.first.map { ($0.turnID, task.owner) }
        })
        XCTAssertEqual(byTurn["t2"], .some("Iris"), "the second half of the split request keeps its owner")
        XCTAssertEqual(byTurn["t3"], .some(nil), "an instruction with nobody named has no owner, not the speaker")
        XCTAssertEqual(byTurn["t4"], .some("Lena"), "the speaker's own promise is still theirs")
    }

    func testANameOnlyGuessedForTheSpeakerDoesNotClearTheOwner() {
        let turns = [turn("t1", "And make the settings screens feel lighter too.", at: 0)]
        let findings = [TaskFinding(turnID: "t1", sentence: turns[0].text, title: "make the settings screens feel lighter",
                                    owner: "Lena")]
        // "S1" was only guessed to be Lena from the conversation, so the model's choice stands.
        let tasks = MeetingAnalysisReducer.tasksFromFindings(findings, turns: turns, floor: [], owners: ["Lena", "Omar"],
                                                             speakerNames: ["S1": "Lena"])
        XCTAssertEqual(tasks.first?.owner, "Lena")
    }

    func testContinuationsAndSameOwner() {
        XCTAssertTrue(MeetingAnalysisReducer.isContinuation("and looks for some sample layouts from similar apps."))
        XCTAssertTrue(MeetingAnalysisReducer.isContinuation("also checks the crash logs"))
        XCTAssertFalse(MeetingAnalysisReducer.isContinuation("Also check the pricing pages."))
        XCTAssertFalse(MeetingAnalysisReducer.isContinuation("and the budget is final."))
        XCTAssertTrue(MeetingAnalysisReducer.sameOwner("Lena", "lena fox"))
        XCTAssertFalse(MeetingAnalysisReducer.sameOwner("Lena", "Omar"))
    }
}
