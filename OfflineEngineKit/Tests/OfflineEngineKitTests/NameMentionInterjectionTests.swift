import XCTest
@testable import OfflineEngineKit

/// An interjection at the start of a line ("Oh, so you finished it?") is not someone being addressed.
final class NameMentionInterjectionTests: XCTestCase {
    private func addressed(_ texts: [String]) -> [String] {
        let turns = texts.enumerated().map { index, text in
            AnalysisTurn(id: "t\(index)", text: text, start: Double(index), end: Double(index) + 1, speaker: nil)
        }
        return NameMentions.scan(turns).filter { $0.kind == .addressed }.map(\.name)
    }

    func testInterjectionsAreNotNames() {
        let names = addressed([
            "Oh, so you finished the poster already?",
            "Ah, that explains the delay.",
            "Uh, I think the hall is booked.",
            "Hey, can you check the projector?"
        ])
        XCTAssertTrue(names.isEmpty, "\(names)")
    }

    func testRealVocativeIsStillFound() {
        XCTAssertEqual(addressed(["Oh, Lena, can you bring the cones?", "Marco, you start."]).sorted(), ["Lena", "Marco"])
    }
}
