import XCTest
@testable import Werk

final class RestTimeLabelTests: XCTestCase {
    func testUnderAMinuteShowsWholeSeconds() {
        XCTAssertEqual(RestTimeLabel.style(remaining: 17), .seconds)
        XCTAssertEqual(RestTimeLabel.style(remaining: 5), .seconds)
        XCTAssertEqual(RestTimeLabel.style(remaining: 59), .seconds)
    }

    func testAMinuteAndUpShowsMinutesSeconds() {
        XCTAssertEqual(RestTimeLabel.style(remaining: 60), .minutesSeconds)
        XCTAssertEqual(RestTimeLabel.style(remaining: 84), .minutesSeconds)
        XCTAssertEqual(RestTimeLabel.style(remaining: 599), .minutesSeconds)
        // 59.2 s could still read "1:00", so it must not clip to seconds-only ("00").
        XCTAssertEqual(RestTimeLabel.style(remaining: 59.2), .minutesSeconds)
    }

    func testWholeSecondsRoundsUpAndClamps() {
        XCTAssertEqual(RestTimeLabel.wholeSeconds(remaining: 16.2), 17)
        XCTAssertEqual(RestTimeLabel.wholeSeconds(remaining: 84), 84)
        XCTAssertEqual(RestTimeLabel.wholeSeconds(remaining: 0), 0)
        XCTAssertEqual(RestTimeLabel.wholeSeconds(remaining: -12), 0)
        XCTAssertEqual(RestTimeLabel.wholeSeconds(remaining: .nan), 0)
        XCTAssertEqual(RestTimeLabel.style(remaining: -1), .seconds)   // finished: "00" until Go
    }
}
