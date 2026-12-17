import XCTest
@testable import iMicLink

final class ReceiverLoadTests: XCTestCase {
    func testSecondUtteranceWithoutLaunchPreservesAndAccumulatesLoadUntilFired() {
        var buffer = ReceiverLoadBuffer()
        XCTAssertFalse(buffer.hasUnlaunchedLoad)

        // Utterance 1: "你好，世界！" -> 4 non-punctuation characters deposited onto the string.
        buffer.beginUtterance()
        let firstAdded = buffer.update(text: "你好，世界！")
        XCTAssertEqual(firstAdded, ["你", "好", "世", "界"])
        var landed: [Character] = []
        while let ch = buffer.consume() { landed.append(ch) }
        XCTAssertEqual(landed, ["你", "好", "世", "界"])
        XCTAssertEqual(buffer.totalDeposited, 4)
        XCTAssertTrue(buffer.hasUnlaunchedLoad)

        // User does NOT launch (no fire()). Session clears liveTranscript and starts utterance 2.
        buffer.beginUtterance()
        XCTAssertEqual(buffer.totalDeposited, 4, "Starting a second utterance must not clear unlaunched dots")
        XCTAssertTrue(buffer.hasUnlaunchedLoad)

        // Utterance 2: "明天见" -> 3 more characters appended on top of utterance 1's 4 dots.
        let secondAdded = buffer.update(text: "明天见")
        XCTAssertEqual(secondAdded, ["明", "天", "见"])
        while let ch = buffer.consume() { landed.append(ch) }
        XCTAssertEqual(landed, ["你", "好", "世", "界", "明", "天", "见"])
        XCTAssertEqual(buffer.totalDeposited, 7)
        XCTAssertTrue(buffer.hasUnlaunchedLoad)

        // Only launching (fire) clears the accumulated load.
        buffer.fire()
        XCTAssertEqual(buffer.totalDeposited, 0)
        XCTAssertFalse(buffer.hasUnlaunchedLoad)

        // Utterance 3 after launch starts fresh from 0.
        buffer.beginUtterance()
        let thirdAdded = buffer.update(text: "好的")
        XCTAssertEqual(thirdAdded, ["好", "的"])
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.totalDeposited, 2)
        XCTAssertTrue(buffer.hasUnlaunchedLoad)
    }

    func testShortOrCancelledSecondUtteranceDoesNotClearUnlaunchedLoad() {
        var buffer = ReceiverLoadBuffer()
        buffer.beginUtterance()
        buffer.update(text: "保留光点")
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.totalDeposited, 4)

        // User taps briefly / cancels before any new text arrives.
        buffer.beginUtterance()
        XCTAssertEqual(buffer.update(text: ""), [])
        XCTAssertEqual(buffer.totalDeposited, 4)
        XCTAssertTrue(buffer.hasUnlaunchedLoad)
    }

    func testSuspendInFlightAndResumeKeepSettledDotsWhileExplicitResetClearsAll() {
        var buffer = ReceiverLoadBuffer()
        buffer.beginUtterance()
        buffer.update(text: "保持")
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.totalDeposited, 2)

        // Backgrounding or transient link probe suspends only in-flight queue, never settled dots.
        buffer.suspendInFlight()
        XCTAssertTrue(buffer.suspended)
        XCTAssertEqual(buffer.totalDeposited, 2)
        XCTAssertTrue(buffer.hasUnlaunchedLoad)
        XCTAssertEqual(buffer.update(text: "忽略暂停期间"), [])

        // Returning to foreground / active link resumes ingestion on top of settled dots.
        buffer.resume()
        XCTAssertFalse(buffer.suspended)
        buffer.beginUtterance()
        let resumed = buffer.update(text: "继续")
        XCTAssertEqual(resumed, ["继", "续"])
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.totalDeposited, 4)

        // Explicit clear / Mac switch wipes everything.
        buffer.reset()
        XCTAssertEqual(buffer.totalDeposited, 0)
        XCTAssertFalse(buffer.hasUnlaunchedLoad)
        XCTAssertFalse(buffer.hasPending)
    }
}
