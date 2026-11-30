import XCTest
@testable import OfflineEngineKit

/// The engine compiles its patterns with `try?`, so a broken pattern would silently
/// stop matching. These tests compile every pattern so a bad one fails here instead.
final class RegexPatternTests: XCTestCase {
    private static let sourcesDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/OfflineEngineKit")

    /// Every single-line raw string literal (`#"..."#`) in the engine sources. A literal joined to
    /// another string with `+` is a fragment of a larger pattern and is checked through the
    /// assembled pattern below instead. Interpolations (`\#(days)`) become a plain word.
    private func rawLiterals() throws -> [(location: String, pattern: String)] {
        // \x22 is a double quote, spelled out so the project's delimiter check sees one plain string.
        let literal = try NSRegularExpression(pattern: #"#\x22((?:[^\x22]|\x22(?!#))*)\x22#"#)
        let interpolation = try NSRegularExpression(pattern: ##"\\#\([^)]*\)"##)
        let files = FileManager.default.enumerator(at: Self.sourcesDirectory, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertFalse(files.isEmpty, "No sources found at \(Self.sourcesDirectory.path)")
        var found: [(String, String)] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                let ns = line as NSString
                for match in literal.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let before = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespaces)
                    let after = ns.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespaces)
                    if before.hasSuffix("+") || after.hasPrefix("+") { continue }
                    let body = ns.substring(with: match.range(at: 1))
                    let pattern = interpolation.stringByReplacingMatches(
                        in: body, range: NSRange(location: 0, length: (body as NSString).length), withTemplate: "a")
                    found.append(("\(file.lastPathComponent):\(index + 1)", pattern))
                }
            }
        }
        return found
    }

    func testEveryRawPatternLiteralCompiles() throws {
        let literals = try rawLiterals()
        XCTAssertGreaterThan(literals.count, 200, "The source scan found too few patterns; check the scanner.")
        let broken = literals.filter { (try? NSRegularExpression(pattern: $0.pattern)) == nil }
        XCTAssertTrue(broken.isEmpty, "Patterns that do not compile: \(broken.map { "\($0.location) \($0.pattern)" })")
    }

    func testAssembledPatternsCompile() {
        XCTAssertNotNil(RegexCache.regex(ActionExtractor.deadlinePattern))
        XCTAssertNotNil(RegexCache.regex(DueDateResolver.datePhrasePattern))
        XCTAssertEqual(ActionExtractor.uncompilableEnglishRulePatterns, [])
    }

    func testCacheReturnsTheSameCompiledExpression() {
        let first = RegexCache.regex(#"\bcache\s+probe\b"#, options: [.caseInsensitive])
        let second = RegexCache.regex(#"\bcache\s+probe\b"#, options: [.caseInsensitive])
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertFalse(first === RegexCache.regex(#"\bcache\s+probe\b"#))
    }

    func testInvalidPatternReturnsNil() {
        XCTAssertNil(RegexCache.regex("(unclosed"))
    }
}
