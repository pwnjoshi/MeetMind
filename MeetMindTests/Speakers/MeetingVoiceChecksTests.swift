import XCTest
@testable import MeetMind

/// Catching a voice that was given the wrong name. Invented names and wording only.
@MainActor
final class MeetingVoiceChecksTests: XCTestCase {
    func testVocatives() {
        XCTAssertEqual(MeetingVoiceChecks.vocative(in: "Iris, what is that?"), "Iris")
        XCTAssertEqual(MeetingVoiceChecks.vocative(in: "And Omar, you continue with the pilot."), "Omar")
        XCTAssertEqual(MeetingVoiceChecks.vocative(in: "How about you, Lena?"), "Lena")
        XCTAssertNil(MeetingVoiceChecks.vocative(in: "Okay, so let's start."))
        XCTAssertNil(MeetingVoiceChecks.vocative(in: "Sir, I am looking at the user segment."))
        XCTAssertNil(MeetingVoiceChecks.vocative(in: "The budget is final."))
    }

    func testTheNameUsedJustBeforeAVoiceSpeaksIsSuggested() {
        let lines: [(voice: String?, text: String)] = [
            ("lead", "Then we have Iris with us."),
            ("lead", "Iris, what is that?"),
            ("v5", "I have been checking all the UI flows."),
            ("lead", "Thanks. How about you, Omar?"),
            ("v4", "I am narrowing down the user segment.")
        ]
        // Voice 5 is wrongly named Omar; the meeting addressed it as Iris.
        XCTAssertEqual(MeetingVoiceChecks.addressedName(voiceKey: "v5", lines: lines, currentName: "Omar"), "Iris")
        // Voice 4 already has the name it was addressed by, so there is nothing to suggest.
        XCTAssertNil(MeetingVoiceChecks.addressedName(voiceKey: "v4", lines: lines, currentName: "Omar Pike"))
        // A voice never addressed by name gets no suggestion.
        XCTAssertNil(MeetingVoiceChecks.addressedName(voiceKey: "lead", lines: lines, currentName: nil))
    }
}
