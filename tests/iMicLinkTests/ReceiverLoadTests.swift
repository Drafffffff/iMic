import XCTest
@testable import iMicLink

final class ReceiverLoadTests: XCTestCase {
    func testSecondUtteranceWithoutLaunchPreservesAndAccumulatesCommittedLoadUntilFired() {
        var buffer = ReceiverLoadBuffer()
        XCTAssertFalse(buffer.hasCommittedLoad)

        // Utterance 1: "你好，世界！" -> 4 non-punctuation characters deposited, then confirmed pasted.
        let id1 = buffer.beginUtterance()
        XCTAssertEqual(id1, 1)
        let firstAdded = buffer.update(text: "你好，世界！")
        XCTAssertEqual(firstAdded, ["你", "好", "世", "界"])
        var landed: [Character] = []
        while let ch = buffer.consume() { landed.append(ch) }
        XCTAssertEqual(landed, ["你", "好", "世", "界"])
        // Tentative live preview alone must NOT arm Return before commitUtterance().
        XCTAssertFalse(buffer.hasCommittedLoad)
        XCTAssertEqual(buffer.currentUtteranceDeposited, 4)

        buffer.commitUtterance()
        XCTAssertTrue(buffer.hasCommittedLoad)
        XCTAssertEqual(buffer.committedDeposited, 4)
        XCTAssertEqual(buffer.committedUtteranceCount, 1)

        // User does NOT launch (no fire()). Utterance 2 starts on top of committed load.
        let id2 = buffer.beginUtterance()
        XCTAssertEqual(id2, 2)
        XCTAssertEqual(buffer.committedDeposited, 4, "Starting a second utterance must not clear committed dots")
        XCTAssertTrue(buffer.hasCommittedLoad)

        let secondAdded = buffer.update(text: "明天见")
        XCTAssertEqual(secondAdded, ["明", "天", "见"])
        while let ch = buffer.consume() { landed.append(ch) }
        buffer.commitUtterance()
        XCTAssertEqual(landed, ["你", "好", "世", "界", "明", "天", "见"])
        XCTAssertEqual(buffer.committedDeposited, 7)
        XCTAssertEqual(buffer.committedUtteranceCount, 2)
        XCTAssertTrue(buffer.hasCommittedLoad)

        // Only launching (fire) clears the accumulated load.
        buffer.fire()
        XCTAssertEqual(buffer.committedDeposited, 0)
        XCTAssertEqual(buffer.committedUtteranceCount, 0)
        XCTAssertFalse(buffer.hasCommittedLoad)

        // Utterance 3 after launch starts fresh from 0.
        buffer.beginUtterance()
        let thirdAdded = buffer.update(text: "好的")
        XCTAssertEqual(thirdAdded, ["好", "的"])
        while buffer.consume() != nil {}
        buffer.commitUtterance()
        XCTAssertEqual(buffer.committedDeposited, 2)
        XCTAssertTrue(buffer.hasCommittedLoad)
    }

    func testCancelledFailedOrUnpastedUtteranceRollsBackWithoutArmingReturn() {
        var buffer = ReceiverLoadBuffer()
        let id1 = buffer.beginUtterance()
        buffer.update(text: "这段被取消了")
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.currentUtteranceDeposited, 6)
        XCTAssertFalse(buffer.hasCommittedLoad)

        // Slide-up cancel, ASR failure, or pasted == false rolls back tentative dots and never arms Return.
        let rolledBack = buffer.rollbackUtterance()
        XCTAssertEqual(rolledBack, id1)
        XCTAssertEqual(buffer.currentUtteranceDeposited, 0)
        XCTAssertEqual(buffer.totalDeposited, 0)
        XCTAssertFalse(buffer.hasCommittedLoad)
        XCTAssertFalse(buffer.hasPending)
        // Idempotent second rollback is a no-op.
        XCTAssertNil(buffer.rollbackUtterance())
    }

    func testCancelledSecondUtteranceRollsBackOnlyRoundTwoAndPreservesRoundOne() {
        var buffer = ReceiverLoadBuffer()
        buffer.beginUtterance()
        buffer.update(text: "第一句")
        while buffer.consume() != nil {}
        buffer.commitUtterance()
        XCTAssertEqual(buffer.committedDeposited, 3)

        let id2 = buffer.beginUtterance()
        buffer.update(text: "第二句误触")
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.currentUtteranceDeposited, 5)

        // Rolling back round 2 returns only id2 and keeps round 1's 3 committed dots intact.
        XCTAssertEqual(buffer.rollbackUtterance(), id2)
        XCTAssertEqual(buffer.currentUtteranceDeposited, 0)
        XCTAssertEqual(buffer.committedDeposited, 3)
        XCTAssertEqual(buffer.committedUtteranceCount, 1)
        XCTAssertTrue(buffer.hasCommittedLoad)

        // Rolling back after round 1 was already committed does nothing.
        XCTAssertNil(buffer.rollbackUtterance())
        XCTAssertEqual(buffer.committedDeposited, 3)
    }

    func testVisualLoadIsBoundedAcrossManyUnlaunchedUtterances() {
        var buffer = ReceiverLoadBuffer()
        let chunk = String(repeating: "测", count: 200)
        for _ in 0..<5 {
            buffer.beginUtterance()
            buffer.update(text: chunk)
            while buffer.consume() != nil {}
            buffer.commitUtterance()
        }
        XCTAssertEqual(buffer.committedDeposited, ReceiverLoadBuffer.maximumVisualLoad)
        XCTAssertEqual(buffer.totalDeposited, ReceiverLoadBuffer.maximumVisualLoad)

        // Burst queue overflow is also bounded.
        buffer.beginUtterance()
        buffer.update(text: String(repeating: "字", count: ReceiverLoadBuffer.maximumVisualLoad + 300))
        XCTAssertLessThanOrEqual(buffer.pendingCount, ReceiverLoadBuffer.maximumVisualLoad)
    }

    func testSuspendInFlightAndResumeKeepCommittedLoadWhileExplicitResetClearsAll() {
        var buffer = ReceiverLoadBuffer()
        buffer.beginUtterance()
        buffer.update(text: "保持")
        while buffer.consume() != nil {}
        buffer.commitUtterance()
        XCTAssertEqual(buffer.committedDeposited, 2)

        // Backgrounding or transient link probe suspends only in-flight queue, never committed dots.
        buffer.suspendInFlight()
        XCTAssertTrue(buffer.suspended)
        XCTAssertEqual(buffer.committedDeposited, 2)
        XCTAssertTrue(buffer.hasCommittedLoad)
        XCTAssertEqual(buffer.update(text: "忽略暂停期间"), [])

        // Returning to foreground / active link resumes ingestion on top of settled dots.
        buffer.resume()
        XCTAssertFalse(buffer.suspended)
        buffer.beginUtterance()
        let resumed = buffer.update(text: "继续")
        XCTAssertEqual(resumed, ["继", "续"])
        while buffer.consume() != nil {}
        buffer.commitUtterance()
        XCTAssertEqual(buffer.committedDeposited, 4)

        // Explicit clear / Mac switch wipes everything.
        buffer.reset()
        XCTAssertEqual(buffer.committedDeposited, 0)
        XCTAssertEqual(buffer.committedUtteranceCount, 0)
        XCTAssertFalse(buffer.hasCommittedLoad)
        XCTAssertFalse(buffer.hasPending)
    }

    func testLateLivePreviewAfterRollbackFireOrResetNeverArmsReturn() {
        // Fresh buffer without beginUtterance must ignore updates.
        var fresh = ReceiverLoadBuffer()
        XCTAssertEqual(fresh.update(text: "未开始录音的迟到文本"), [])
        XCTAssertNil(fresh.consume())
        XCTAssertFalse(fresh.hasCommittedLoad)
        XCTAssertEqual(fresh.previous, "")

        // Repro A: pasted == false -> rollbackUtterance -> late Speech final callback (even after resume()).
        var afterRollback = ReceiverLoadBuffer()
        _ = afterRollback.beginUtterance()
        _ = afterRollback.update(text: "前景切走了")
        while afterRollback.consume() != nil {}
        XCTAssertNotNil(afterRollback.rollbackUtterance())
        XCTAssertFalse(afterRollback.hasCommittedLoad)
        // Late Speech callback arrives after rollback (with and without an intervening resume()).
        XCTAssertEqual(afterRollback.update(text: "前景切走了迟到回调"), [])
        XCTAssertNil(afterRollback.consume())
        XCTAssertFalse(afterRollback.hasCommittedLoad)
        XCTAssertEqual(afterRollback.totalDeposited, 0)
        afterRollback.resume()
        XCTAssertEqual(afterRollback.update(text: "再次迟到回调"), [])
        XCTAssertNil(afterRollback.consume())
        XCTAssertFalse(afterRollback.hasCommittedLoad)
        XCTAssertEqual(afterRollback.previous, "")

        // Repro B: fast launch (fire) while Speech still finishing -> late callback -> next round cancelled.
        var afterFire = ReceiverLoadBuffer()
        _ = afterFire.beginUtterance()
        _ = afterFire.update(text: "快弹射")
        while afterFire.consume() != nil {}
        afterFire.commitUtterance()
        XCTAssertTrue(afterFire.hasCommittedLoad)
        afterFire.fire()
        XCTAssertFalse(afterFire.hasCommittedLoad)
        XCTAssertEqual(afterFire.update(text: "快弹射迟到尾音"), [])
        XCTAssertNil(afterFire.consume())
        XCTAssertFalse(afterFire.hasCommittedLoad)
        afterFire.resume()
        XCTAssertEqual(afterFire.update(text: "快弹射二次迟到尾音"), [])
        XCTAssertNil(afterFire.consume())
        XCTAssertFalse(afterFire.hasCommittedLoad)
        // Next utterance starts and is cancelled: must still NOT arm Return.
        _ = afterFire.beginUtterance()
        _ = afterFire.update(text: "取消这一句")
        while afterFire.consume() != nil {}
        XCTAssertNotNil(afterFire.rollbackUtterance())
        XCTAssertFalse(afterFire.hasCommittedLoad)

        // After reset(): late callback must also be completely ignored.
        var afterReset = ReceiverLoadBuffer()
        _ = afterReset.beginUtterance()
        _ = afterReset.update(text: "清空前")
        while afterReset.consume() != nil {}
        afterReset.commitUtterance()
        afterReset.reset()
        XCTAssertFalse(afterReset.hasCommittedLoad)
        XCTAssertEqual(afterReset.update(text: "清空后迟到文本"), [])
        XCTAssertNil(afterReset.consume())
        XCTAssertFalse(afterReset.hasCommittedLoad)
        XCTAssertEqual(afterReset.totalDeposited, 0)
        XCTAssertEqual(afterReset.previous, "")
    }

    func testFocusLostRetainsTextAndDotsOnStringWithoutArmingBareReturn() {
        var buffer = ReceiverLoadBuffer()
        let id1 = buffer.beginUtterance()
        _ = buffer.update(text: "焦点丢了但是字不能丢")
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.currentUtteranceDeposited, 10)

        // Focus lost: retain instead of rollback or commit.
        XCTAssertTrue(buffer.retainUtterance(text: "焦点丢了，但是字不能丢。"))
        XCTAssertTrue(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendCount, 1)
        XCTAssertEqual(buffer.pendingResendText, "焦点丢了，但是字不能丢。")
        XCTAssertEqual(buffer.pendingResendUtteranceIDs, [id1])
        XCTAssertEqual(buffer.pendingResendDeposited, 10)
        // Bare Return must NOT be armed while text is unpasted.
        XCTAssertFalse(buffer.hasCommittedLoad)
        XCTAssertFalse(buffer.hasUnlaunchedLoad)

        // Subsequent rollback after retention is a no-op and preserves held text.
        XCTAssertNil(buffer.rollbackUtterance())
        XCTAssertTrue(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendDeposited, 10)

        // Late Apple Speech preview callback after retain must not pollute buffer or arm Return.
        XCTAssertEqual(buffer.update(text: "迟到回调内容"), [])
        XCTAssertNil(buffer.consume())
        XCTAssertFalse(buffer.hasCommittedLoad)
    }

    func testRetainSeedsVisualDotsEvenWhenLivePreviewProducedZeroCharacters() {
        var buffer = ReceiverLoadBuffer()
        _ = buffer.beginUtterance()
        XCTAssertEqual(buffer.currentUtteranceDeposited, 0)
        XCTAssertFalse(buffer.hasPending)

        XCTAssertTrue(buffer.retainUtterance(text: "没有实时预览也要留光点！"))
        XCTAssertTrue(buffer.hasPending)
        var consumed: [Character] = []
        while let ch = buffer.consume() { consumed.append(ch) }
        XCTAssertEqual(consumed.count, 11)
        XCTAssertEqual(buffer.pendingResendDeposited, 11)
        XCTAssertFalse(buffer.hasCommittedLoad)
        XCTAssertEqual(buffer.pendingResendText, "没有实时预览也要留光点！")
    }

    func testConsecutiveUnpastedUtterancesAccumulateSafelyWithVisualCapAndSmartJoin() {
        var buffer = ReceiverLoadBuffer()

        // Chinese consecutive rounds join seamlessly without artificial spaces.
        _ = buffer.beginUtterance()
        _ = buffer.update(text: "第一段话")
        while buffer.consume() != nil {}
        XCTAssertTrue(buffer.retainUtterance(text: "第一段话。"))

        _ = buffer.beginUtterance()
        _ = buffer.update(text: "第二段话")
        while buffer.consume() != nil {}
        XCTAssertTrue(buffer.retainUtterance(text: "第二段话。"))

        XCTAssertEqual(buffer.pendingResendCount, 2)
        XCTAssertEqual(buffer.pendingResendText, "第一段话。第二段话。")
        XCTAssertEqual(buffer.pendingResendDeposited, 8)
        XCTAssertFalse(buffer.hasCommittedLoad)

        // English consecutive rounds insert a single space between ASCII segments.
        XCTAssertEqual(
            ReceiverLoadBuffer.joinPendingSegments(["First sentence.", "Second sentence."]),
            "First sentence. Second sentence."
        )

        // Visual dots remain bounded by maximumVisualLoad across many retained rounds.
        let longText = String(repeating: "留", count: 220)
        for _ in 0..<4 {
            _ = buffer.beginUtterance()
            _ = buffer.update(text: longText)
            while buffer.consume() != nil {}
            _ = buffer.retainUtterance(text: longText)
        }
        XCTAssertEqual(buffer.pendingResendDeposited, ReceiverLoadBuffer.maximumVisualLoad)
        XCTAssertEqual(buffer.totalDeposited, ReceiverLoadBuffer.maximumVisualLoad)
        XCTAssertEqual(buffer.pendingResendCount, 6)
    }

    func testCancelledSecondRoundPreservesHeldFirstRoundWithoutArmingReturn() {
        var buffer = ReceiverLoadBuffer()
        let heldID = buffer.beginUtterance()
        _ = buffer.update(text: "保留的第一句")
        while buffer.consume() != nil {}
        XCTAssertTrue(buffer.retainUtterance(text: "保留的第一句"))

        // Round 2 starts, gets live preview, then user slides up to cancel / ASR fails.
        let cancelledID = buffer.beginUtterance()
        _ = buffer.update(text: "取消的第二句")
        while buffer.consume() != nil {}
        XCTAssertEqual(buffer.rollbackUtterance(), cancelledID)

        // Only round 2 rolled back; round 1 stays safely held on the string.
        XCTAssertTrue(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendUtteranceIDs, [heldID])
        XCTAssertEqual(buffer.pendingResendText, "保留的第一句")
        XCTAssertEqual(buffer.pendingResendDeposited, 6)
        XCTAssertFalse(buffer.hasCommittedLoad)
    }

    func testRefillPromotionAndRefillAndSendCleanupAndDiscardIsolation() {
        // Scenario 1: Refill (type only) -> promotes held text to committed load (prevents duplicate paste).
        var buffer = ReceiverLoadBuffer()
        _ = buffer.beginUtterance()
        _ = buffer.update(text: "回到输入框重填")
        while buffer.consume() != nil {}
        XCTAssertTrue(buffer.retainUtterance(text: "回到输入框重填"))
        XCTAssertTrue(buffer.hasPendingResend)
        XCTAssertFalse(buffer.hasCommittedLoad)

        buffer.promotePendingResendToCommitted()
        XCTAssertFalse(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendText, "")
        XCTAssertTrue(buffer.hasCommittedLoad)
        XCTAssertEqual(buffer.committedDeposited, 7)
        XCTAssertEqual(buffer.committedUtteranceCount, 1)

        // Now launching Return clears all committed load.
        buffer.fire()
        XCTAssertFalse(buffer.hasCommittedLoad)
        XCTAssertFalse(buffer.hasPendingResend)
        XCTAssertEqual(buffer.totalDeposited, 0)

        // Scenario 2: Mixed committed round 1 + held round 2 -> Refill & Send (`fire`) clears both.
        _ = buffer.beginUtterance()
        _ = buffer.update(text: "已填入")
        while buffer.consume() != nil {}
        buffer.commitUtterance()

        let heldID = buffer.beginUtterance()
        _ = buffer.update(text: "待重发")
        while buffer.consume() != nil {}
        XCTAssertTrue(buffer.retainUtterance(text: "待重发"))
        XCTAssertTrue(buffer.hasCommittedLoad)
        XCTAssertTrue(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendText, "待重发", "Only unpasted round 2 should be resent, never round 1")

        // If user discards held round 2, round 1 committed load remains intact.
        let discarded = buffer.discardPendingResend()
        XCTAssertEqual(discarded, [heldID])
        XCTAssertFalse(buffer.hasPendingResend)
        XCTAssertTrue(buffer.hasCommittedLoad)
        XCTAssertEqual(buffer.committedDeposited, 3)

        // Re-add held round 3 and complete Refill & Send (`fire`).
        _ = buffer.beginUtterance()
        _ = buffer.update(text: "重发并发送")
        while buffer.consume() != nil {}
        XCTAssertTrue(buffer.retainUtterance(text: "重发并发送"))
        buffer.fire()
        XCTAssertFalse(buffer.hasCommittedLoad)
        XCTAssertFalse(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendText, "")
        XCTAssertEqual(buffer.totalDeposited, 0)
    }

    func testSuspendPreservesHeldTextWhileResetClearsAll() {
        var buffer = ReceiverLoadBuffer()
        _ = buffer.beginUtterance()
        _ = buffer.update(text: "断线也不能丢")
        while buffer.consume() != nil {}
        XCTAssertTrue(buffer.retainUtterance(text: "断线也不能丢"))

        // Transient disconnect / backgrounding must keep held text & dots.
        buffer.suspendInFlight()
        XCTAssertTrue(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendText, "断线也不能丢")
        XCTAssertEqual(buffer.pendingResendDeposited, 6)

        buffer.resume()
        XCTAssertTrue(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendText, "断线也不能丢")

        // Explicit full reset (switching Mac / clearing all) wipes everything.
        buffer.reset()
        XCTAssertFalse(buffer.hasPendingResend)
        XCTAssertEqual(buffer.pendingResendText, "")
        XCTAssertEqual(buffer.totalDeposited, 0)
    }
}
