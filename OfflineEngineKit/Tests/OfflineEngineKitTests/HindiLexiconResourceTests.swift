import XCTest
@testable import OfflineEngineKit

/// The Devanagari lexicon lives in `Resources/hindi_lexicon.txt`. A missing or truncated
/// resource would silently weaken every Hindi feature, so its shape is pinned here.
final class HindiLexiconResourceTests: XCTestCase {
    func testResourceLoadsEveryEntry() {
        let lines = HindiText.lexiconSource.split(whereSeparator: { $0.isNewline })
        XCTAssertEqual(lines.count, 308, "hindi_lexicon.txt should hold 308 entry lines")
        for line in lines {
            let parts = line.split(separator: "=", maxSplits: 1)
            XCTAssertEqual(parts.count, 2, "Malformed lexicon line: \(line)")
        }
        XCTAssertGreaterThan(HindiText.lexicon.count, 400)
    }

    func testFirstAndLastEntriesResolve() {
        XCTAssertEqual(HindiText.lexicon[HindiText.normalized("\u{092E}\u{0948}\u{0902}")], "main")
        XCTAssertEqual(HindiText.lexicon[HindiText.normalized("\u{092B}\u{094D}\u{0932}\u{094B}")], "flow")
    }
}
