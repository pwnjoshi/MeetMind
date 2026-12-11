import XCTest
@testable import OfflineEngineKit

/// Speech recognition often drops punctuation, so a promise can sit in the middle of one long sentence
/// ("the venue part i will call the caterer"). Invented lines only.
final class SelfCommitmentRunOnTests: XCTestCase {
    private let context = ExtractionContext(participants: ["Lena", "Omar"], speakerNames: ["S1": "Lena"])

    private func tasks(_ text: String) -> [SuggestedTask] {
        ActionExtractor.tasks(in: [AnalysisTurn(id: "t1", text: text, start: 0, end: 4, speaker: "S1")], context: context)
    }

    func testAPromiseInsideAnUnpunctuatedSentenceIsATaskForTheSpeaker() {
        let found = tasks("so the venue part i will call the caterer all right")
        XCTAssertEqual(found.count, 1, "\(found.map(\.title))")
        XCTAssertEqual(found.first?.owner, "Lena")
        XCTAssertEqual(found.first?.title.lowercased().hasPrefix("call the caterer"), true, "\(found.map(\.title))")
        XCTAssertFalse(found.first?.title.lowercased().contains("all right") ?? true)
    }

    func testHesitationSoundsAreLeftOutOfTheTitle() {
        let found = tasks("the poster part and uh i will print the uh flyers")
        XCTAssertEqual(found.first?.title.lowercased().hasPrefix("print the flyers"), true, "\(found.map(\.title))")
    }

    func testClausesAndConditionsAreNotPromises() {
        for text in ["you know what i will do is wait and see",
                     "because i will be away next week the room stays empty",
                     "the venue is fine if i will get the deposit back",
                     "the hall part i will tell you"] {
            XCTAssertTrue(tasks(text).isEmpty, text)
        }
    }
}
