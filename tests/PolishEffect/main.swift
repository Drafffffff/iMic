import AppKit
import ApplicationServices
import XCTest

final class PolishEffectTests: XCTestCase {
    func testProtectionScanDistinguishesMissingAttributesFromReadFailures() {
        typealias Attribute = PolishCaptureSafety.Attribute
        let role = Attribute(value: "AXTextField" as CFString, error: .success)
        let missing = Attribute(value: nil, error: .attributeUnsupported)
        let noValue = Attribute(value: nil, error: .noValue)
        let children = Attribute(value: [] as CFArray, error: .success)
        let unprotected = Attribute(value: kCFBooleanFalse, error: .success)
        XCTAssertTrue(PolishCaptureSafety.readableNode(role: role, subrole: missing, protectedContent: unprotected, children: children))
        XCTAssertTrue(PolishCaptureSafety.readableNode(role: role, subrole: noValue, protectedContent: missing, children: missing))
        for error in [AXError.cannotComplete, .invalidUIElement, .failure, .apiDisabled] {
            let failed = Attribute(value: nil, error: error)
            // A readable role does not prove that an unread child tree is empty,
            // or that inaccessible protection/subrole flags are false.
            XCTAssertFalse(PolishCaptureSafety.readableNode(role: role, subrole: missing, protectedContent: unprotected, children: failed))
            XCTAssertFalse(PolishCaptureSafety.readableNode(role: role, subrole: failed, protectedContent: unprotected, children: children))
            XCTAssertFalse(PolishCaptureSafety.readableNode(role: role, subrole: missing, protectedContent: failed, children: children))
        }
        XCTAssertFalse(PolishCaptureSafety.readableNode(role: missing, subrole: missing, protectedContent: missing, children: missing))
        XCTAssertFalse(PolishCaptureSafety.readableNode(role: role, subrole: missing, protectedContent: unprotected,
            children: Attribute(value: "not an AX children array" as CFString, error: .success)))
        XCTAssertFalse(PolishCaptureSafety.readableNode(role: role, subrole: missing, protectedContent: unprotected,
            children: Attribute(value: ["not an AX element"] as CFArray, error: .success)))
    }

    func testBatchedAXErrorsPreserveFailureReason() throws {
        for expected in [AXError.cannotComplete, .invalidUIElement, .attributeUnsupported, .noValue] {
            var raw = expected
            let encoded = try XCTUnwrap(AXValueCreate(.axError, &raw))
            let decoded = PolishCaptureSafety.Attribute.batched(encoded)
            XCTAssertEqual(decoded.error, expected)
            XCTAssertNil(decoded.value)
        }
        let role = PolishCaptureSafety.Attribute.batched("AXTextField" as CFString)
        XCTAssertEqual(role.error, .success)
        XCTAssertEqual(role.value as? String, "AXTextField")
    }

    func testCaptureRejectsFallbackWindowOutsideScannedRoot() throws {
        let root = CGRect(x: 100, y: 100, width: 600, height: 400)
        let overlapping = root.offsetBy(dx: 30, dy: 20)
        // choose intentionally supports a geometry fallback for AX animation;
        // that fallback must never inherit a different window's screenshot trust.
        let selected = try XCTUnwrap(PolishWindowSelection.choose([
            .init(id: 7, pid: 42, frame: overlapping, layer: 0, visible: true)
        ], pid: 42, preferred: root))
        XCTAssertFalse(PolishCaptureSafety.matchesScannedWindow(selected: selected.frame, scanned: root))
        XCTAssertFalse(PolishCaptureSafety.matchesScannedWindow(selected: root, scanned: nil))
        XCTAssertTrue(PolishCaptureSafety.matchesScannedWindow(selected: root, scanned: root))
        XCTAssertTrue(PolishCaptureSafety.matchesScannedWindow(selected: root.offsetBy(dx: 0.5, dy: 0.5), scanned: root))
    }

    func testWindowCaptureRequiresCompleteProtectionScan() {
        // Captured field is early in the tree; an unread sibling may be a secure field.
        XCTAssertFalse(PolishCaptureSafety.allowsCapture(hasWindow: true, visited: 2, discovered: 3, protectedSeen: false, unreadableSeen: false))
        // Both node and time budget exhaustion leave undiscovered protection unknown.
        XCTAssertFalse(PolishCaptureSafety.allowsCapture(hasWindow: true, visited: 2_000, discovered: 2_001, protectedSeen: false, unreadableSeen: false))
        XCTAssertFalse(PolishCaptureSafety.allowsCapture(hasWindow: true, visited: 3, discovered: 3, protectedSeen: true, unreadableSeen: false))
        XCTAssertFalse(PolishCaptureSafety.allowsCapture(hasWindow: true, visited: 3, discovered: 3, protectedSeen: false, unreadableSeen: true))
        XCTAssertFalse(PolishCaptureSafety.allowsCapture(hasWindow: false, visited: 1, discovered: 1, protectedSeen: false, unreadableSeen: false))
        XCTAssertTrue(PolishCaptureSafety.allowsCapture(hasWindow: true, visited: 3, discovered: 3, protectedSeen: false, unreadableSeen: false))
    }

    func testOverlayFrameNeverMovesToFitTheVisibleWorkArea() {
        _ = NSApplication.shared
        let rect = NSRect(x: -2568, y: 21, width: 2576, height: 1343)
        let panel = SweepPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        XCTAssertEqual(panel.constrainFrameRect(rect, to: NSScreen.screens.last), rect)
        XCTAssertFalse(panel.canBecomeKey); XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isVisible, "A geometry test must not open a foreground window")
        panel.close()
    }
    func testInitialAndFinalRowsUseTheActualSecondaryScreenPanelOrigin() {
        let screenTop: CGFloat = 1440
        let glyph = CGRect(x: -2266, y: 1287, width: 346, height: 17)
        let requested = CGRect(x: -2568, y: 21, width: 2576, height: 1343)
        let displaced = requested.offsetBy(dx: 0, dy: -8)
        let initial = SweepPanelCoordinates.row(glyph, panel: requested, screenTop: screenTop)
        let final = SweepPanelCoordinates.row(glyph, panel: displaced, screenTop: screenTop)
        XCTAssertEqual(initial.minY+requested.minY, final.minY+displaced.minY)
        XCTAssertEqual(screenTop-(initial.maxY+requested.minY), glyph.minY)
        let wrongScreenY = screenTop-(initial.maxY+displaced.minY)
        XCTAssertEqual(wrongScreenY-glyph.minY, 8, "Using the requested origin after AppKit shifts the panel reproduces the initial downward offset")
        let point = SweepPanelCoordinates.point(CGPoint(x: glyph.maxX, y: glyph.midY), panel: displaced, screenTop: screenTop)
        XCTAssertEqual(point.x+displaced.minX, glyph.maxX)
        XCTAssertEqual(screenTop-point.y-displaced.minY, glyph.midY)
    }

    func testBottomAnchoredShrinkFollowsTheVisibleTopInsteadOfTheBottom() {
        let old = CGRect(x: 20, y: 300, width: 500, height: 90)
        let new = CGRect(x: 25, y: 330, width: 500, height: 60)
        let delta = FieldFollow.delta(from: old, to: new)
        XCTAssertEqual(delta.dx, 5); XCTAssertEqual(delta.dy, 30)
        // An underline under row 1 must move down with the new top edge.
        XCTAssertEqual(CGRect(x: 30, y: 310, width: 100, height: 20).offsetBy(dx: delta.dx, dy: delta.dy).minY, 340)
        XCTAssertEqual(FieldFollow.delta(from: old, to: CGRect(x: 20, y: 300, width: 500, height: 160)).dy, 0)
    }
    func testFieldResizeIsFollowableButWindowReplacementIsFatal() {
        let old = FieldFollow.Geometry(windowID: 1, window: CGRect(x: 0, y: 0, width: 800, height: 600),
            element: CGRect(x: 20, y: 300, width: 500, height: 90), visible: CGRect(x: 20, y: 300, width: 500, height: 90))
        var new = old; new.element.origin.y += 30; new.visible.origin.y += 30; new.element.size.height -= 30
        XCTAssertEqual(FieldFollow.classify(old: old, new: new), .followable)
        new = old; new.windowID = 2
        XCTAssertEqual(FieldFollow.classify(old: old, new: new), .fatal)
        new = old; new.window.origin.y += 30
        XCTAssertEqual(FieldFollow.classify(old: old, new: new), .fatal)
        XCTAssertEqual(FieldFollow.classify(old: old, new: nil), .fatal)
    }
    func testAnimatedGeometryResetsStabilityAndBoundsTheVisualDeadline() {
        var geometry = FieldFollow.Geometry(windowID: 1, window: CGRect(x: 0, y: 0, width: 800, height: 600),
            element: CGRect(x: 20, y: 300, width: 500, height: 90), visible: CGRect(x: 20, y: 300, width: 500, height: 90))
        var tracker = FieldFollow.Stability()
        tracker.observe(geometry, at: 0)
        tracker.observe(geometry, at: 0.03)
        XCTAssertNil(tracker.stableSince)
        tracker.observe(geometry, at: 0.06)
        XCTAssertEqual(tracker.stableSince, 0.06)
        XCTAssertEqual(tracker.deadline(start: 0), 0.36, accuracy: 0.001)
        geometry.visible.origin.y += 1
        tracker.observe(geometry, at: 0.09)
        XCTAssertNil(tracker.stableSince)
        XCTAssertEqual(tracker.deadline(start: 0), 0.9)
        tracker.observe(geometry, at: 0.85); tracker.observe(geometry, at: 0.88)
        XCTAssertEqual(tracker.deadline(start: 0), 0.9)
    }
    func testEstimateUsesLatestFieldOriginExactlyOnceAfterFollowing() {
        let old = CGRect(x: 20, y: 100, width: 120, height: 90)
        let new = CGRect(x: 30, y: 130, width: 120, height: 60)
        let rows = [CGRect(x: 30, y: 110, width: 70, height: 20), CGRect(x: 30, y: 135, width: 70, height: 20)]
        let estimate = PolishEndpointEstimate.layout(original: String(repeating: "字", count: 14), final: "字字字", rows: rows,
            field: new, referenceField: old)
        XCTAssertEqual(estimate.first?.minX, 40)
        XCTAssertEqual(estimate.first?.minY, 140)
    }

    func testWindowFallbackIncludesFloatingDialogButNeverOtherApp() {
        let main = PolishWindowSelection.Candidate(id: 1, pid: 10, frame: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 0, visible: true)
        let dialog = PolishWindowSelection.Candidate(id: 2, pid: 10, frame: CGRect(x: 100, y: 100, width: 400, height: 200), layer: 8, visible: true)
        let otherApp = PolishWindowSelection.Candidate(id: 3, pid: 11, frame: dialog.frame, layer: 8, visible: true)
        XCTAssertEqual(PolishWindowSelection.choose([otherApp, dialog, main], pid: 10)?.id, 2)
        XCTAssertNil(PolishWindowSelection.choose([otherApp], pid: 10))
        XCTAssertEqual(PolishWindowSelection.choose([dialog, main], pid: 10, preferred: main.frame)?.id, 1)
    }
    func testWindowFallbackRejectsMenuAndInvisibleWindows() {
        let rect = CGRect(x: 10, y: 10, width: 400, height: 200)
        let menu = PolishWindowSelection.Candidate(id: 1, pid: 10, frame: rect, layer: 101, visible: true)
        let hidden = PolishWindowSelection.Candidate(id: 2, pid: 10, frame: rect, layer: 0, visible: false)
        XCTAssertNil(PolishWindowSelection.choose([menu, hidden], pid: 10))
    }
    func testSingleLineCanLocateShortVisibleTailOfLongValue() {
        let visible = "这里是搜索框实际可见的结尾"
        let expected = String(repeating: "前面已经横向隐藏的文字", count: 20)+visible
        XCTAssertNil(TextRegionMatcher.match(expected: expected, fragments: [visible]))
        let match = TextRegionMatcher.locate(expected: expected, fragments: [visible], allowClipped: true)
        XCTAssertEqual(match?.spans.map(\.fragment), [0])
        XCTAssertEqual(match?.includesEnd, true)
    }
    func testSingleLineMiddleSliceDoesNotClaimHiddenEndpoint() {
        let visible = "这里是横向滚动后可见的中间文字"
        let match = TextRegionMatcher.locate(expected: "隐藏的开头"+visible+"隐藏的结尾", fragments: [visible], allowClipped: true)
        XCTAssertNotNil(match)
        XCTAssertEqual(match?.includesEnd, false)
    }
    func testSingleLineRejectsRepeatedOrVeryShortVisibleText() {
        let visible = "搜索框里重复出现的文字"
        XCTAssertNil(TextRegionMatcher.locate(expected: "隐藏开头"+visible, fragments: [visible, visible], allowClipped: true))
        XCTAssertNil(TextRegionMatcher.locate(expected: "隐藏开头后面的好的", fragments: ["好的"], allowClipped: true))
    }
    func testSingleLineDoesNotMatchSmallPhraseInUnrelatedDraft() {
        let visible = "本轮输入的独特结尾"
        XCTAssertNil(TextRegionMatcher.locate(expected: "已经隐藏的前缀"+visible,
            fragments: [String(repeating: "其他旧草稿内容", count: 20)+visible], allowClipped: true))
    }
    func testLongScrollingDocumentStillHasVisibleAnimationRegion() {
        let content = CGRect(x: 20, y: -4000, width: 700, height: 5000)
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)
        let viewport = CGRect(x: 20, y: 300, width: 700, height: 220)
        XCTAssertFalse(window.contains(content))
        XCTAssertEqual(TextViewport.visible(content: content, window: window, clips: [viewport]), viewport)
    }
    func testNestedScrollContainersClipLongDocumentAndExcludeHiddenArea() {
        let content = CGRect(x: 20, y: -4000, width: 700, height: 5000)
        let visible = TextViewport.visible(content: content, window: CGRect(x: 0, y: 0, width: 800, height: 600),
                     clips: [CGRect(x: 20, y: 200, width: 700, height: 350), CGRect(x: 20, y: 300, width: 700, height: 150)])
        XCTAssertEqual(visible, CGRect(x: 20, y: 300, width: 700, height: 150))
        XCTAssertNil(TextViewport.visible(content: content, window: CGRect(x: 0, y: 1200, width: 800, height: 600), clips: []))
    }
    func testGesturesStayLockedThroughPostWriteRelease() {
        var effect = PolishEffectLifecycle()
        XCTAssertFalse(effect.blocksGestures)
        effect.beginPreparation()
        XCTAssertTrue(effect.blocksGestures)
        XCTAssertTrue(effect.visualPrepared())
        effect.sweepFinished()
        XCTAssertTrue(effect.blocksGestures)
        XCTAssertTrue(effect.beginWriting())
        XCTAssertTrue(effect.blocksGestures)
        XCTAssertTrue(effect.beginRelease())
        XCTAssertTrue(effect.blocksGestures, "Committing text is not the end of its release animation")
        effect.finish()
        XCTAssertFalse(effect.blocksGestures)
    }
    func testShortSingleLineExpandsWithoutWrapping() {
        let rows = PolishEndpointEstimate.layout(original: "字字", final: String(repeating: "字", count: 8),
                    rows: [CGRect(x: 10, y: 10, width: 20, height: 20)], field: CGRect(x: 0, y: 0, width: 120, height: 100))
        XCTAssertEqual(rows, [CGRect(x: 10, y: 10, width: 80, height: 20)])
    }
    func testShortSingleLineBecomesThreeLines() {
        let rows = PolishEndpointEstimate.layout(original: "字字", final: String(repeating: "字", count: 25),
                    rows: [CGRect(x: 10, y: 10, width: 20, height: 20)], field: CGRect(x: 0, y: 0, width: 120, height: 100))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map(\.width), [90, 90, 70])
    }
    func testUpwardGrowingFieldRebasesOriginalText() {
        let rows = PolishEndpointEstimate.layout(original: "字字", final: String(repeating: "字", count: 25),
                    rows: [CGRect(x: 10, y: 110, width: 20, height: 20)], field: CGRect(x: 0, y: 0, width: 120, height: 140),
                    referenceField: CGRect(x: 0, y: 100, width: 120, height: 40))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.minY, 10)
        XCTAssertEqual(rows.last?.minY, 60)
    }
    func testOverflowingGrowthKeepsFinalRailAndEndpointTogether() {
        let field = CGRect(x: 0, y: 0, width: 120, height: 40)
        let original = [CGRect(x: 10, y: 10, width: 20, height: 20)]
        let final = String(repeating: "字", count: 25)
        let rows = PolishEndpointEstimate.layout(original: "字字", final: final, rows: original, field: field)
        let end = PolishEndpointEstimate.endpoint(original: "字字", final: final, rows: original, field: field)
        XCTAssertEqual(rows.last?.width, 70)
        XCTAssertEqual(end, rows.last.map { CGPoint(x: $0.maxX, y: $0.midY) })
        XCTAssertTrue(rows.allSatisfy { field.contains($0) })
    }
    func testEstimatedRailsShrinkToFinalTextAndDiscardOldRows() {
        let rows = [CGRect(x: 10, y: 10, width: 100, height: 20), CGRect(x: 10, y: 34, width: 100, height: 20)]
        let final = PolishEndpointEstimate.layout(original: String(repeating: "字", count: 20), final: String(repeating: "字", count: 6),
                                                 rows: rows, field: CGRect(x: 0, y: 0, width: 120, height: 100))
        XCTAssertEqual(final, [CGRect(x: 10, y: 10, width: 60, height: 20)])
    }
    func testEstimatedRailsRespectExplicitLineBreakAndFinalTail() {
        let final = PolishEndpointEstimate.layout(original: String(repeating: "字", count: 10), final: "字字\n字字字",
                    rows: [CGRect(x: 10, y: 10, width: 100, height: 20)], field: CGRect(x: 0, y: 0, width: 120, height: 100))
        XCTAssertEqual(final.count, 2)
        XCTAssertEqual(final.last?.width, 30)
        XCTAssertGreaterThan(final[1].minY, final[0].maxY)
    }
    func testShorterResultMovesEstimatedEndpointUp() {
        let rows = [CGRect(x: 10, y: 10, width: 100, height: 20), CGRect(x: 10, y: 34, width: 100, height: 20)]
        let point = PolishEndpointEstimate.endpoint(original: String(repeating: "字", count: 20), final: String(repeating: "字", count: 10),
                                                    rows: rows, field: CGRect(x: 0, y: 0, width: 120, height: 100))
        XCTAssertEqual(point?.y, 20)
        XCTAssertEqual(point?.x, 110)
    }
    func testLongerResultWrapsToANewEstimatedLine() {
        let rows = [CGRect(x: 10, y: 10, width: 100, height: 20), CGRect(x: 10, y: 34, width: 100, height: 20)]
        let point = PolishEndpointEstimate.endpoint(original: String(repeating: "字", count: 20), final: String(repeating: "字", count: 25),
                                                    rows: rows, field: CGRect(x: 0, y: 0, width: 120, height: 100))
        XCTAssertEqual(point?.y, 68)
        XCTAssertEqual(point?.x, 60)
    }
    func testEstimatedEndpointPreservesFirstLineDraftIndent() {
        let rows = [CGRect(x: 50, y: 10, width: 60, height: 20), CGRect(x: 10, y: 34, width: 100, height: 20)]
        let point = PolishEndpointEstimate.endpoint(original: String(repeating: "字", count: 16), final: String(repeating: "字", count: 5),
                                                    rows: rows, field: CGRect(x: 0, y: 0, width: 120, height: 100))
        XCTAssertEqual(point, CGPoint(x: 100, y: 20))
    }
    func testEstimatedEndpointIsClampedToViewport() {
        let field = CGRect(x: 0, y: 0, width: 120, height: 70)
        let point = PolishEndpointEstimate.endpoint(original: String(repeating: "字", count: 100), final: String(repeating: "字", count: 500),
                    rows: [CGRect(x: 10, y: 10, width: 100, height: 20)], field: field, visibleUnits: 10)
        XCTAssertNotNil(point)
        XCTAssertTrue(field.contains(point!))
    }
    func testSlowResultHoldsAfterIntroUntilResultIsReady() {
        var flow = PolishEffectLifecycle()
        flow.beginPreparation()
        XCTAssertTrue(flow.visualPrepared())
        flow.sweepFinished()
        XCTAssertEqual(flow.phase, .holding)
        XCTAssertTrue(flow.beginWriting())
        XCTAssertEqual(flow.phase, .writing)
    }
    func testFastResultWritesImmediatelyAndLateOCRCannotStartSweep() {
        var flow = PolishEffectLifecycle()
        flow.beginPreparation()
        XCTAssertTrue(flow.beginWriting())
        XCTAssertFalse(flow.visualPrepared())
        flow.skipVisual()
        flow.sweepFinished()
        XCTAssertEqual(flow.phase, .writing)
        XCTAssertFalse(flow.beginWriting())
    }
    func testTerminalWideTextSkipsBothVisualPassesAndWritesOnce() {
        let effect = TextPolishEffect()
        var commits = 0, finishes = 0
        effect.onVisualFinished = { finishes += 1 }
        effect.prepare(pid: getpid(), element: nil, text: "Rex 中文", isTerminal: true,
                       allowed: { true }, interrupted: { XCTFail("No takeover") })
        XCTAssertEqual(effect.phase, .skipped)
        effect.deliverAfterSweep {
            commits += 1
            XCTAssertEqual(effect.phase, .writing)
            effect.deliverAfterSweep { XCTFail("Reentrant write") }
            effect.finishDelivery(succeeded: true, finalText: "润色完成", verified: false)
        }
        effect.deliverAfterSweep { XCTFail("Duplicate write") }
        XCTAssertEqual(commits, 1)
        XCTAssertEqual(finishes, 1)
        XCTAssertEqual(effect.phase, .finished)
        XCTAssertFalse(effect.didShowSweep)
        XCTAssertFalse(effect.blocksGestures)
    }
    func testResultArrivingMidSweepDoesNotRemoveOverlay() {
        var flow = PolishEffectLifecycle()
        flow.beginPreparation(); XCTAssertTrue(flow.visualPrepared())
        XCTAssertEqual(flow.phase, .sweeping)
        XCTAssertFalse(flow.beginRelease())
        XCTAssertTrue(flow.beginWriting())
        flow.sweepFinished()
        XCTAssertEqual(flow.phase, .writing)
        XCTAssertTrue(flow.beginRelease())
        XCTAssertFalse(flow.beginRelease())
        XCTAssertFalse(flow.beginWriting())
    }
    func testMissingGeometryDoesNotBlockFinalResult() {
        var flow = PolishEffectLifecycle()
        flow.beginPreparation(); flow.skipVisual()
        XCTAssertTrue(flow.beginWriting())
    }
    func testCancelledIntroCannotResumeFromLateOCRorResult() {
        var flow = PolishEffectLifecycle()
        flow.beginPreparation(); flow.cancel()
        XCTAssertFalse(flow.visualPrepared())
        flow.sweepFinished(); flow.skipVisual()
        XCTAssertFalse(flow.beginWriting())
    }
    func testFailedWriteCanFinishWithoutSuccessRelease() {
        var flow = PolishEffectLifecycle()
        flow.skipVisual()
        XCTAssertTrue(flow.beginWriting()); flow.finish()
        XCTAssertFalse(flow.beginRelease())
        XCTAssertFalse(flow.beginWriting())
    }
    func testNewPreparationDoesNotInheritPreviousResult() {
        var flow = PolishEffectLifecycle()
        XCTAssertTrue(flow.beginWriting())
        flow.finish(); flow.beginPreparation()
        XCTAssertEqual(flow.phase, .locating)
        XCTAssertTrue(flow.visualPrepared())
    }
    func testOCRFragmentsMergeIntoRowsInReadingOrder() {
        let firstLeft = CGRect(x: 20, y: 100, width: 80, height: 18)
        let firstRight = CGRect(x: 110, y: 101, width: 90, height: 17)
        let second = CGRect(x: 20, y: 125, width: 150, height: 18)
        XCTAssertEqual(SweepLineLayout.rows(in: [second, firstRight, .zero, firstLeft]),
                       [firstLeft.union(firstRight), second])
    }
    func testSeparateLinesDoNotBecomeOneParagraphBox() {
        let rows = [CGRect(x: 10, y: 20, width: 100, height: 18),
                    CGRect(x: 10, y: 42, width: 60, height: 18)]
        XCTAssertEqual(SweepLineLayout.rows(in: rows), rows)
    }
    func testParagraphHasExactlyOneEndpointAtItsLastRow() {
        // Three wrapped lines, a blank line, then two more lines.
        let rows = [CGRect(x: 20, y: 100, width: 300, height: 18),
                    CGRect(x: 20, y: 124, width: 300, height: 18),
                    CGRect(x: 20, y: 148, width: 120, height: 18),
                    CGRect(x: 20, y: 196, width: 300, height: 18),
                    CGRect(x: 20, y: 220, width: 80, height: 18)]
        XCTAssertEqual(SweepLineLayout.paragraphs(rows), [0..<3, 3..<5])
        XCTAssertEqual(SweepLineLayout.paragraphEnds(rows), [2, 4])
        XCTAssertEqual(SweepLineLayout.paragraphEnds(Array(rows.prefix(3))), [2])
        XCTAssertEqual(SweepLineLayout.paragraphEnds([rows[0]]), [0])
        XCTAssertTrue(SweepLineLayout.paragraphEnds([]).isEmpty)
    }
    func testLinesShareParagraphHeightAndSnapContinuationIndent() {
        let rows = [CGRect(x: 32, y: 100, width: 260, height: 20),   // first-line indent kept
                    CGRect(x: 21, y: 130, width: 280, height: 16),   // OCR jitter on left/height
                    CGRect(x: 20, y: 156, width: 90, height: 18)]
        let lines = SweepLineLayout.lines(in: rows)
        XCTAssertEqual(lines.map(\.height), [18, 18, 18])
        XCTAssertEqual(lines.map(\.maxY), rows.map(\.maxY))
        XCTAssertEqual(lines[0].minX, 32)
        XCTAssertEqual(lines[1].minX, 20)
        XCTAssertEqual(lines[1].maxX, rows[1].maxX)
    }
    func testTightLineSpacingKeepsRailsOffTheNextLine() {
        let rows = [CGRect(x: 20, y: 100, width: 300, height: 24), CGRect(x: 20, y: 126, width: 200, height: 24)]
        let lines = SweepLineLayout.lines(in: rows)
        XCTAssertEqual(lines[1].minY-lines[0].maxY, 6, accuracy: 0.01)
        XCTAssertEqual(lines[0].minY, 100)
        XCTAssertEqual(lines[1], rows[1])
    }
    func testStrokeFollowsTextSize() {
        XCTAssertEqual(SweepLineLayout.stroke(lineHeight: 11), 1)
        XCTAssertEqual(SweepLineLayout.stroke(lineHeight: 18), 1)
        XCTAssertEqual(SweepLineLayout.stroke(lineHeight: 28), 2)
        XCTAssertEqual(SweepLineLayout.stroke(lineHeight: 80), 2)
    }
    func testSingleLineEstimateStaysCentredInsideField() {
        let field = CGRect(x: 100, y: 50, width: 400, height: 30)
        let short = try! XCTUnwrap(SweepLineLayout.singleLineEstimate(field: field, text: "搜索 iMic"))
        XCTAssertEqual(short.midY, field.midY, accuracy: 0.01)
        XCTAssertTrue(field.contains(short))
        let long = try! XCTUnwrap(SweepLineLayout.singleLineEstimate(field: field, text: String(repeating: "很长的文字", count: 40)))
        XCTAssertTrue(field.contains(long))
        XCTAssertGreaterThan(long.width, short.width)
        XCTAssertNil(SweepLineLayout.singleLineEstimate(field: CGRect(x: 0, y: 0, width: 400, height: 200), text: "多行"))
        XCTAssertNil(SweepLineLayout.singleLineEstimate(field: field, text: ""))
    }
    func testFieldScopedOCRAllowsInFieldChromeAfterTail() {
        let text = "这是本轮口述并写入输入框的完整文字需要在字数统计后面依然能够被正确定位"
        let fragments = [text, "36/2000"]
        XCTAssertNil(TextRegionMatcher.locate(expected: String(repeating: "已滚出的内容", count: 30)+text, fragments: fragments))
        XCTAssertNotNil(TextRegionMatcher.locate(expected: String(repeating: "已滚出的内容", count: 30)+text,
                                                 fragments: fragments, fieldScoped: true))
        // Ambiguity protection still applies inside a field.
        XCTAssertNil(TextRegionMatcher.locate(expected: text, fragments: [text, text, "36/2000"], fieldScoped: true))
    }
    func testLineSegmentsTrimBreaksSkipBlankLinesAndMarkParagraphs() {
        let text = "第一段第一行第一段第二行\n\n第二段\r\n第三段\u{2028}软换行   \n" as NSString
        func segment(_ location: Int, _ length: Int) -> (String, Bool)? {
            TextLineSegment.visible(NSRange(location: location, length: length), in: text).map { (text.substring(with: $0.range), $0.endsParagraph) }
        }
        XCTAssertEqual(segment(0, 6)?.0, "第一段第一行")
        XCTAssertEqual(segment(0, 6)?.1, false)            // soft wrap inside a paragraph
        XCTAssertEqual(segment(6, 7)?.0, "第一段第二行")
        XCTAssertEqual(segment(6, 7)?.1, true)
        XCTAssertNil(segment(13, 1))                       // blank line
        XCTAssertEqual(segment(14, 5)?.0, "第二段")         // CRLF trimmed
        XCTAssertEqual(segment(14, 5)?.1, true)
        XCTAssertEqual(segment(19, 4)?.0, "第三段")         // line separator is not a paragraph break
        XCTAssertEqual(segment(19, 4)?.1, false)
        XCTAssertEqual(segment(23, 7)?.1, true)
        XCTAssertNil(TextLineSegment.visible(NSRange(location: 0, length: 4), in: "   \n" as NSString))
    }
    func testMisreadEndsStillCoverTheWholeLine() {
        // OCR misreads the first two and last two characters of the line.
        let text = "哎我来试试在这里输入的效果呢请再验证一次OCR的位置是否正确"
        let ocr = "哀，戎来试试在这里输入的效果呢。请再验证一次 OCR 的位置是否正嗬。"
        let match = TextRegionMatcher.locate(expected: text, fragments: [ocr], fieldScoped: true)
        XCTAssertEqual(match?.spans, [TextRegionMatcher.Span(fragment: 0, range: NSRange(location: 0, length: (ocr as NSString).length))])
        XCTAssertEqual(match?.includesEnd, true)
    }
    func testDraftBeforeTranscriptOnSameLineIsNotCovered() {
        let draft = "原稿开头的文字，"
        let text = "这是本轮新输入的一段文字需要准确定位"
        let match = TextRegionMatcher.locate(expected: text, fragments: [draft+text+"。"], fieldScoped: true)
        XCTAssertEqual(match?.spans.first?.range.location, (draft as NSString).length)
        XCTAssertEqual(NSMaxRange(match!.spans[0].range), (draft+text+"。" as NSString).length)
    }
    func testShortTranscriptMatchesOnlyAUniqueExactOccurrenceInsideAField() {
        XCTAssertEqual(TextRegionMatcher.locate(expected: "好的", fragments: ["搜索：好的"], fieldScoped: true)?.spans.first?.range,
                       NSRange(location: 3, length: 2))
        XCTAssertNil(TextRegionMatcher.locate(expected: "好的", fragments: ["好的，好的"], fieldScoped: true))
        XCTAssertNil(TextRegionMatcher.locate(expected: "好的", fragments: ["搜索：好的"]))
        XCTAssertNil(TextRegionMatcher.locate(expected: "好", fragments: ["好"], fieldScoped: true))
    }
    func testWindowOCRIgnoresLineNumberGutter() {
        let lines = ["今天下午三点开会讨论输入框动画", "的细节以及终端里的下划线位置", "最后统一替换成整理后的内容"]
        let fragments = ["12", lines[0], "13", lines[1], "14", lines[2]]
        let match = TextRegionMatcher.locate(expected: lines.joined(), fragments: fragments)
        XCTAssertEqual(match?.spans.map(\.fragment), [1, 3, 5])
        XCTAssertEqual(TextRegionMatcher.locate(expected: "好的呀", fragments: ["7", "回复：好的呀"])?.spans.first?.fragment, 1)
        XCTAssertNil(TextRegionMatcher.locate(expected: "好的", fragments: ["回复：好的"]))
    }
    /// A white canvas with dark "glyph" blocks; returns the image and helpers.
    private func canvas(width: Int, height: Int, glyphs: [CGRect]) -> InkImage {
        var pixels = [UInt8](repeating: 250, count: width*height)
        for glyph in glyphs {
            for y in Int(glyph.minY)..<Int(glyph.maxY) { for x in Int(glyph.minX)..<Int(glyph.maxX) { pixels[y*width+x] = 30 } }
        }
        return InkImage(pixels: pixels, width: width, height: height)
    }
    func testInkBoundsSnapsFloatingOCRBoxToGlyphs() {
        // Glyph band y 40..<60, x 20..<200; Vision's box floats 6px low and 10px wide.
        let image = canvas(width: 300, height: 120, glyphs: [CGRect(x: 20, y: 40, width: 180, height: 20)])
        let box = CGRect(x: 14, y: 46, width: 196, height: 22)
        let refined = InkBounds.refine(box, in: image, window: 20...90)
        XCTAssertEqual(refined, CGRect(x: 20, y: 40, width: 180, height: 20))
    }
    func testInkBoundsStaysOffNeighbouringLines() {
        let image = canvas(width: 300, height: 140, glyphs: [CGRect(x: 20, y: 20, width: 200, height: 20),
                                                             CGRect(x: 20, y: 50, width: 150, height: 20),
                                                             CGRect(x: 20, y: 80, width: 180, height: 20)])
        let middle = InkBounds.refine(CGRect(x: 18, y: 52, width: 160, height: 22), in: image, window: 45...75)
        XCTAssertEqual(middle, CGRect(x: 20, y: 50, width: 150, height: 20))
    }
    func testInkBoundsRecoversClippedTrailingGlyphOnlyAtLineEnd() {
        // Text 20..<160 plus a separate trailing 。 at 166..<174 that OCR clipped.
        let image = canvas(width: 300, height: 100, glyphs: [CGRect(x: 20, y: 30, width: 140, height: 20),
                                                             CGRect(x: 166, y: 42, width: 8, height: 8)])
        let box = CGRect(x: 20, y: 30, width: 140, height: 20)
        XCTAssertEqual(InkBounds.refine(box, in: image, window: 10...70, extendRight: true)?.maxX, 174)
        XCTAssertEqual(InkBounds.refine(box, in: image, window: 10...70)?.maxX, 160)
    }
    func testInkBoundsWorksOnDarkBackgroundsAndRejectsEmptyBoxes() {
        var pixels = [UInt8](repeating: 20, count: 200*80)
        for y in 30..<46 { for x in 40..<150 { pixels[y*200+x] = 230 } }
        let dark = InkImage(pixels: pixels, width: 200, height: 80)
        XCTAssertEqual(InkBounds.refine(CGRect(x: 36, y: 33, width: 120, height: 18), in: dark, window: 10...70),
                       CGRect(x: 40, y: 30, width: 110, height: 16))
        let blank = canvas(width: 200, height: 80, glyphs: [])
        XCTAssertNil(InkBounds.refine(CGRect(x: 36, y: 33, width: 120, height: 18), in: blank, window: 10...70))
    }
    func testRowStaggerIsOrderedAndHandoffRemainsBounded() {
        for count in [1, 3, 8, 40] {
            let delays = (0..<count).map { SweepLineLayout.delay(row: $0, lineCount: count) }
            XCTAssertEqual(delays, delays.sorted())
            XCTAssertEqual(delays[0], 0)
            XCTAssertLessThanOrEqual(SweepLineLayout.duration(lineCount: count), 0.5)
            XCTAssertEqual(delays.last! + SweepLineLayout.lineDuration,
                           SweepLineLayout.duration(lineCount: count), accuracy: 0.0001)
        }
    }
    func testSuccessfulPolishWinsExactlyOnce() {
        var choice = PolishFinalChoice()
        XCTAssertEqual(choice.settle(raw: "原文", polished: " 整理后的文字\n"), "整理后的文字")
        XCTAssertNil(choice.settle(raw: "原文", polished: nil))
        XCTAssertEqual(choice.source, .polished)
    }
    func testTimeoutWinsOverLateResponse() {
        var choice = PolishFinalChoice()
        XCTAssertEqual(choice.settle(raw: "百炼完整原文", polished: nil), "百炼完整原文")
        XCTAssertNil(choice.settle(raw: "百炼完整原文", polished: "迟到的润色"))
        XCTAssertEqual(choice.source, .original)
    }
    func testEmptyPolishFallsBackWithoutDroppingOriginal() {
        var choice = PolishFinalChoice()
        XCTAssertEqual(choice.settle(raw: "完整原文", polished: " \n"), "完整原文")
    }
    func testFindsOwnedTextAcrossWrappedLinesAndExcludesDraft() {
        let draft = "原稿不要覆盖。"
        let fragments = [draft + "今天讨论覆盖层的视觉效果", "希望扫光只覆盖本轮新增的文字", "然后一次替换成整理后的内容"]
        let text = "今天讨论覆盖层的视觉效果，希望扫光只覆盖本轮新增的文字，然后一次替换成整理后的内容。"
        let result = TextRegionMatcher.match(expected: text, fragments: fragments)
        XCTAssertEqual(result?.count, 3)
        XCTAssertEqual(result?.first?.range.location, draft.utf16.count)
        XCTAssertEqual(result?.last?.fragment, 2)
    }
    func testNormalizationKeepsOriginalUTF16Coordinates() {
        let draft = "旧稿👩🏽‍💻："
        let text = "今天讨论 IMIC 的文字覆盖效果，最终只回写一次完整结果。"
        let fragment = draft + "今天讨论ｉＭｉｃ的文字覆盖效果最终只回写一次完整结果"
        let result = TextRegionMatcher.match(expected: text, fragments: [fragment])
        XCTAssertEqual(result?.first?.range.location, draft.utf16.count)
        XCTAssertEqual(result?.count, 1)
    }
    func testOneOCRSubstitutionDoesNotLoseWholeRegion() {
        let expected = "今天讨论文字区域的覆盖效果希望高亮只覆盖本轮新增的文字同时保留之前已经写好的原稿内容"
        let source = expected.replacingOccurrences(of: "高亮", with: "高壳")
        XCTAssertNotNil(TextRegionMatcher.match(expected: expected, fragments: [source]))
    }
    func testRepeatedDraftIsAmbiguousAndMustNotBeHighlighted() {
        let text = "这是一段可能在原稿和本轮输入中重复出现的完整文字"
        XCTAssertNil(TextRegionMatcher.match(expected: text, fragments: [text, text]))
    }
    func testUnrelatedTextAndShortCommonWordsAreRejected() {
        XCTAssertNil(TextRegionMatcher.match(expected: "完整的语音识别文字需要及时保留", fragments: ["这是另一段完全无关的原稿内容"]))
        XCTAssertNil(TextRegionMatcher.match(expected: "好的", fragments: ["之前的原稿里也有好的两个字"]))
    }
    func testVeryLongDictationMatchesVisibleTailBeyondMatcherBudget() {
        let suffix = "最后可见的本轮文字包含一个独特结论：滚动输入框必须按可见区域定位动画，并保留屏幕外已经输入的全部内容。"
        let text = String(repeating: "这部分已经滚出输入框的可见区域。", count: 300)+suffix
        let result = TextRegionMatcher.match(expected: text, fragments: ["旧草稿的尾部", suffix])
        XCTAssertEqual(result?.map(\.fragment), [1])
        // The line has no letters after the transcript: the span snaps to the line end, period included.
        XCTAssertEqual(result?.last?.range.length, (suffix as NSString).length)
    }
    func testOnlyVisibleSuffixOfLongTranscriptCanBeMatched() {
        let suffix = "这是当前输入框最后可见的文字需要保留完整的逐行区域并在润色结束后播放扫光"
        let text = String(repeating: "前面已经滚出屏幕的内容", count: 30) + suffix
        let result = TextRegionMatcher.match(expected: text, fragments: ["其他原稿", suffix])
        XCTAssertEqual(result?.first?.fragment, 1)
    }
    func testCancelledSessionCannotPublishMatch() {
        XCTAssertNil(TextRegionMatcher.match(expected: "这是一段完整的测试文字", fragments: ["这是一段完整的测试文字"], cancelled: { true }))
    }
    func testMissingPermissionOrLocationReleasesFinalDeliveryImmediately() {
        let effect = TextPolishEffect()
        var commits = 0
        effect.deliverAfterSweep { commits += 1 }
        XCTAssertEqual(commits, 1)
        effect.cancel()
        XCTAssertFalse(effect.didShowSweep)
    }
}

func runWindowOnlyFixture() {
    TextPolishEffect.prewarm()
    let app = NSApplication.shared; app.setActivationPolicy(.regular)
    let previous = NSWorkspace.shared.frontmostApplication
    let panel = NSPanel(contentRect: NSRect(x: 180, y: 340, width: 650, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    panel.title = "iMic · WINDOW OCR TEST"; panel.level = .floating
    let preview = "这个自定义对话框没有暴露可编辑的辅助功能输入框。\n需要在所属窗口内识别本轮文字，再播放逐行扫光效果。"
    let final = "自定义对话框通过窗口截图定位本轮文字。\n没有标准输入框时，也可以对可见文字播放扫光。"
    let label = NSTextField(wrappingLabelWithString: preview)
    label.frame = NSRect(x: 24, y: 36, width: 600, height: 100)
    label.font = .systemFont(ofSize: 21); label.textColor = .white
    panel.contentView?.addSubview(label)
    panel.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
    let effect = TextPolishEffect()
    DispatchQueue.main.asyncAfter(deadline: .now()+2) {
        let pid = ProcessInfo.processInfo.processIdentifier
        effect.prepare(pid: pid, element: nil, text: preview,
                       allowed: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }, interrupted: {})
        DispatchQueue.main.asyncAfter(deadline: .now()+4) {
            effect.deliverAfterSweep {
                label.stringValue = final
                effect.finishDelivery(succeeded: true, finalText: final, verified: false)
                print("VISUAL_WINDOW_ONLY sweep=\(effect.didShowSweep) commits=1 floating=true")
                DispatchQueue.main.asyncAfter(deadline: .now()+1.4) {
                    effect.cancel(); panel.orderOut(nil); previous?.activate(options: []); app.stop(nil)
                    if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { app.postEvent(event, atStart: true) }
                }
            }
        }
    }
    app.run()
}

func runSingleLineFixture() {
    TextPolishEffect.prewarm()
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let previous = NSWorkspace.shared.frontmostApplication
    let window = NSWindow(contentRect: NSRect(x: 200, y: 330, width: 540, height: 140), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "iMic · SINGLE LINE TEST"
    let field = NSTextField(frame: NSRect(x: 30, y: 50, width: 480, height: 36))
    field.font = .systemFont(ofSize: 20)
    field.isEditable = true; field.isSelectable = true; field.cell?.usesSingleLineMode = true
    field.cell?.wraps = false; field.cell?.isScrollable = true
    let preview = String(repeating: "前面的文字横向隐藏。", count: 12)+"这里是输入框当前可见的独特尾部文字"
    let final = preview+"，这是润色后的结论。"
    field.stringValue = preview
    window.contentView?.addSubview(field)
    window.makeKeyAndOrderFront(nil); window.makeFirstResponder(field)
    app.activate(ignoringOtherApps: true)
    func scrollToEnd() {
        if let editor = field.currentEditor() as? NSTextView {
            editor.setSelectedRange(NSRange(location: (field.stringValue as NSString).length, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
    }
    let effect = TextPolishEffect()
    DispatchQueue.main.asyncAfter(deadline: .now()+2) {
        scrollToEnd()
        let pid = ProcessInfo.processInfo.processIdentifier
        let target = InputTarget.capture(pid: pid)
        print("VISUAL_SINGLE_LINE focus=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)")
        effect.prepare(pid: pid, element: target.visualElement, text: preview,
                       allowed: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }, interrupted: {})
        DispatchQueue.main.asyncAfter(deadline: .now()+4) {
            effect.deliverAfterSweep {
                field.stringValue = final; scrollToEnd()
                effect.finishDelivery(succeeded: true, finalText: final, verified: false)
                print("VISUAL_SINGLE_LINE sweep=\(effect.didShowSweep) commits=1 chars=\(final.count)")
                DispatchQueue.main.asyncAfter(deadline: .now()+1.3) {
                    effect.cancel(); window.orderOut(nil); previous?.activate(options: [])
                    app.stop(nil)
                    if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { app.postEvent(event, atStart: true) }
                }
            }
        }
    }
    app.run()
}

if CommandLine.arguments.contains("--window-only") {
    runWindowOnlyFixture()
} else if CommandLine.arguments.contains("--single-line") {
    runSingleLineFixture()
} else if CommandLine.arguments.contains("--visual") {
    TextPolishEffect.prewarm()
    let previous = NSWorkspace.shared.frontmostApplication
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: NSRect(x: 180, y: 280, width: 760, height: 270), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "iMic · POLISH SWEEP TEST"
    let growing = CommandLine.arguments.contains("--grow")
    let long = CommandLine.arguments.contains("--long")
    let paragraphs = CommandLine.arguments.contains("--paragraphs")
    let text = NSTextView(frame: NSRect(x: 24, y: 24, width: 712, height: growing ? 70 : 210))
    text.font = .systemFont(ofSize: 19)
    text.backgroundColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1)
    text.textColor = .white
    text.textContainerInset = NSSize(width: 12, height: 12)
    if growing { text.isVerticallyResizable = false }
    let prefix = growing || long ? "" : "原稿：这一行需要保留，不能被扫光覆盖。\n"
    let paragraphText = "第一段说明覆盖效果，段落末尾只出现一个橙色端点，并检查自动换行后的每一行。\n\n第二段在空行之后开始，空行不能让定位失败。\n第三段只用单个换行分隔，也要有自己的端点。"
    let preview = paragraphs ? paragraphText : long ? String(repeating: "较早输入的内容已经滚动到可见区域以外，需要保留完整正文。", count: 80)+"这是本轮长文独有的可见尾段。动画需要跟随当前可见文字，不能因为整篇文档高度超出窗口就停止。我们继续检查自动滚动后的每一行坐标是否仍然可以获取。" : growing ? "请把这句话扩展为四行说明文字" : "今天讨论文字区域覆盖的效果希望高亮只覆盖这次新增的文字不要覆盖前面的原稿继续补充一段较长的文字检查自动换行后每一行的坐标最后统一替换成整理后的内容"
    text.string = prefix + preview
    if long {
        let scroll = NSScrollView(frame: NSRect(x: 24, y: 24, width: 712, height: 210))
        scroll.hasVerticalScroller = true
        text.isVerticallyResizable = true
        text.textContainer?.containerSize = NSSize(width: 690, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        window.contentView?.addSubview(scroll)
        text.sizeToFit(); text.scrollRangeToVisible(NSRange(location: (text.string as NSString).length, length: 0))
    } else { window.contentView?.addSubview(text) }
    window.makeKeyAndOrderFront(nil); window.makeFirstResponder(text)
    app.activate(ignoringOtherApps: true)
    let effect = TextPolishEffect()
    var choice = PolishFinalChoice()
    let fallback = CommandLine.arguments.contains("--fallback")
    let raw = "今天讨论文字区域覆盖的效果，希望高亮只覆盖这次新增的文字，不覆盖前面的原稿。继续补充较长文字，检查自动换行后的坐标，最后统一替换。"
    let polished = paragraphs ? paragraphText.replacingOccurrences(of: "说明", with: "描述") : long ? preview+"最后补充一句润色后的结论。" : growing ? "第一行：文字从少量扩展成更完整的内容。\n第二行：输入框需要在结果写入后向上增高。\n第三行：新增的底线从左侧展开，并跟随新的文字区域。\n第四行：等待整体对齐后，再播放结束效果。" : "今天讨论文字区域的覆盖效果：高亮仅覆盖本轮新增内容，保留原稿；自动换行后仍能准确定位，最后统一替换为整理后的文字。"
    let mode = paragraphs ? "paragraphs" : long ? "long" : growing ? "grow" : CommandLine.arguments.contains("--cancel") ? "cancel" : CommandLine.arguments.contains("--slow") ? "slow" : fallback ? "fallback" : "fast"
    var phaseTimer: Timer?
    var captured = Set<PolishEffectLifecycle.Phase>()
    func finishFixture() {
        phaseTimer?.invalidate(); effect.cancel(); window.orderOut(nil)
        previous?.activate(options: []); app.stop(nil)
        // A CLI-owned AppKit run loop can remain inside nextEvent after stop()
        // when the visual path was skipped and no window event wakes it.
        if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                         timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            app.postEvent(wake, atStart: true)
        }
    }
    phaseTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { _ in
        let phase = effect.phase
        guard [.sweeping, .holding, .releasing].contains(phase), !captured.contains(phase) else { return }
        captured.insert(phase)
        print("VISUAL_PHASE=\(phase)")
        DispatchQueue.main.asyncAfter(deadline: .now()+0.04) {
            guard window.isVisible, NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return }
            let capture = Process(); capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            let r = window.frame, top = NSScreen.screens.first?.frame.maxY ?? 0
            capture.arguments = ["-x", "-R\(Int(r.minX)),\(Int(top-r.maxY)),\(Int(r.width)),\(Int(r.height))", "/tmp/imic-sweep-\(mode)-\(phase).png"]
            try? capture.run()
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + (long ? 2.0 : 0.5)) {
        let pid = ProcessInfo.processInfo.processIdentifier
        print("VISUAL_FOCUS ready=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)")
        let target = InputTarget.capture(pid: pid)
        effect.prepare(pid: pid, element: target.visualElement, text: preview,
                       allowed: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }, interrupted: {})
        if mode == "cancel" {
            DispatchQueue.main.asyncAfter(deadline: .now()+0.25) { effect.cancel() }
        }
        let resultDelay = long ? 8.0 : (mode == "slow" || growing) ? 3.0 : mode == "fast" ? 0.03 : 1.2
        DispatchQueue.main.asyncAfter(deadline: .now()+resultDelay) {
            precondition(text.string == prefix+preview, "Intermediate ASR leaked to UI")
            let final = choice.settle(raw: raw, polished: fallback ? nil : polished)!
            var commits = 0
            effect.deliverAfterSweep {
                commits += 1
                text.string = prefix+final
                if long {
                    text.sizeToFit(); text.scrollRangeToVisible(NSRange(location: (text.string as NSString).length, length: 0))
                    print("VISUAL_LONG chars=\(final.count) documentHeight=\(Int(text.frame.height))")
                }
                if growing {
                    DispatchQueue.main.asyncAfter(deadline: .now()+0.08) {
                        text.setFrameSize(NSSize(width: 712, height: 210))
                        print("VISUAL_GROW fieldHeight=70->210")
                    }
                }
                precondition(commits == 1)
                precondition(choice.settle(raw: raw, polished: "迟到结果") == nil)
                effect.finishDelivery(succeeded: true, finalText: final,
                                      verified: !CommandLine.arguments.contains("--unverified"))
                print("VISUAL_COMMIT source=\(fallback ? "original" : "polished") sweep=\(effect.didShowSweep) commits=\(commits)")
                DispatchQueue.main.asyncAfter(deadline: .now()+0.9) { finishFixture() }
            }
            if mode == "cancel" {
                DispatchQueue.main.asyncAfter(deadline: .now()+0.8) {
                    precondition(commits == 0, "Cancelled animation committed stale text")
                    precondition(text.string == prefix+preview)
                    print("VISUAL_CANCEL commits=0 textUnchanged=true")
                    finishFixture()
                }
            }
        }
    }
    app.run()
} else {
    let suite = XCTestSuite(forTestCaseClass: PolishEffectTests.self)
    suite.run()
    guard let result = suite.testRun, result.executionCount > 0 else { fatalError("未发现扫光测试") }
    exit(result.totalFailureCount == 0 ? 0 : 1)
}
