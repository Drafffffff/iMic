import Foundation
import XCTest

final class InputRangeTests: XCTestCase {
    func testExplicitClearRequiresAnEditableTextRole() {
        XCTAssertTrue(InputTarget.clearRoleAllowed("AXTextArea", valueSettable: true))
        XCTAssertTrue(InputTarget.clearRoleAllowed("AXTextField", valueSettable: true))
        XCTAssertFalse(InputTarget.clearRoleAllowed("AXWebArea", valueSettable: true))
        XCTAssertFalse(InputTarget.clearRoleAllowed("AXTextArea", valueSettable: false))
        XCTAssertFalse(InputTarget.clearRoleAllowed(nil, valueSettable: true))
        XCTAssertTrue(InputTarget.clearRoleAllowed("AXTextArea", valueSettable: false, selectedTextSettable: true))
        XCTAssertFalse(InputTarget.clearRoleAllowed("AXWebArea", valueSettable: false, selectedTextSettable: true))
        XCTAssertFalse(InputTarget.clearRoleAllowed("AXTextField", valueSettable: true, subrole: "AXSecureTextField"))
        XCTAssertFalse(InputTarget.clearRoleAllowed("AXTextArea", valueSettable: true, editable: false))
        XCTAssertFalse(InputTarget.clearRoleAllowed("AXTextArea", valueSettable: true, selectedTextSettable: false))
    }

    func testElectronEditorsStayInKeyboardCompatibilityWhenRangesAppear() {
        // The polish sweep turns on AXManualAccessibility; the next capture must not
        // switch Qoder/Cursor/VS Code inputs to AX tail selection.
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.qoder.ide", electron: true, webArea: true, canObserveRange: true), .keyboard)
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.example.webview", webArea: true, canObserveRange: true), .finalOnly)
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.industryai.duiyoudakaifa", canObserveRange: true), .finalOnly)
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.apple.TextEdit", canObserveRange: true), .verifiedRange)
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.openai.codex", canObserveRange: true), .keyboard)
        XCTAssertTrue(InputTarget.isElectron(URL(fileURLWithPath: "/Applications/Cursor.app"))
                      || !FileManager.default.fileExists(atPath: "/Applications/Cursor.app"))
        XCTAssertFalse(InputTarget.isElectron(URL(fileURLWithPath: "/System/Applications/TextEdit.app")))
        XCTAssertFalse(InputTarget.isElectron(nil))
    }

    func testUnknownKeyboardSelectionDoesNotAcceptGhostCompletion() {
        XCTAssertEqual(InputTarget.keyboardInitialPreparation(selection: nil), .ready,
                       "An unreadable editor must receive text without a speculative Right or Tab key")
        XCTAssertEqual(InputTarget.keyboardInitialPreparation(selection: CFRange(location: 12, length: 0)), .ready)
        XCTAssertEqual(InputTarget.keyboardInitialPreparation(selection: CFRange(location: 4, length: 3)), .collapseSelection)
    }

    func testClearRequiresTheCompleteUnchangedFieldSelection() {
        let text = "清空👨‍👩‍👧‍👦这个输入框"
        XCTAssertTrue(InputTarget.clearSelectionMatches(original: text, current: text,
            selected: CFRange(location: 0, length: text.utf16.count)))
        XCTAssertFalse(InputTarget.clearSelectionMatches(original: text, current: text,
            selected: CFRange(location: 0, length: text.count)), "AX ranges use UTF-16, not graphemes")
        XCTAssertFalse(InputTarget.clearSelectionMatches(original: text, current: text,
            selected: CFRange(location: 1, length: text.utf16.count - 1)))
        XCTAssertFalse(InputTarget.clearSelectionMatches(original: text, current: text + "用户新输入",
            selected: CFRange(location: 0, length: text.utf16.count)))
        XCTAssertFalse(InputTarget.clearSelectionMatches(original: text, current: nil, selected: nil))
        XCTAssertFalse(InputTarget.clearSelectionMatches(original: "", current: "", selected: CFRange(location: 0, length: 0)))
    }

    func testSelectionFailureRecoversBeforeKeyboardFallbackWithoutWriting() {
        var selectionVisible = true
        var writes = 0
        let outcome = InputTailTransaction.perform(
            select: { false }, verify: { XCTFail("Cannot verify failed selection"); return false },
            restoreOriginal: { selectionVisible = false; return true },
            write: { writes += 1; return true }, restoreFinal: { true })
        XCTAssertEqual(outcome, .keyboard)
        XCTAssertFalse(selectionVisible)
        XCTAssertEqual(writes, 0)
    }

    func testTailVerificationFailureFallsBackOnlyAfterRecovery() {
        var calls: [String] = []
        let outcome = InputTailTransaction.perform(
            select: { calls.append("select"); return true },
            verify: { calls.append("verify"); return false },
            restoreOriginal: { calls.append("restore"); return true },
            write: { calls.append("write"); return true }, restoreFinal: { true })
        XCTAssertEqual(outcome, .keyboard)
        XCTAssertEqual(calls, ["select", "verify", "restore"])
    }

    func testUnrecoverableSelectionOrUserTakeoverBlocksFallback() {
        let outcome = InputTailTransaction.perform(
            select: { true }, verify: { false }, restoreOriginal: { false },
            write: { XCTFail("Must not modify text after failed recovery"); return true },
            restoreFinal: { XCTFail("Must not move caret after takeover"); return true })
        XCTAssertEqual(outcome, .blocked)
    }

    func testWriteThatTakesEffectButReportsFailureIsNeverReplayed() {
        var text = "原稿你好啊"
        var writes = 0
        let outcome = InputTailTransaction.perform(
            select: { true }, verify: { true },
            restoreOriginal: { XCTFail("Cannot restore old state after a write"); return true },
            write: { writes += 1; text = "原稿你好"; return false },
            restoreFinal: { XCTFail("Await fresh evidence after ambiguous write"); return true })
        XCTAssertEqual(outcome, .needsConfirmation)
        XCTAssertEqual(text, "原稿你好")
        XCTAssertEqual(writes, 1)
    }

    func testCaretFailureAfterSuccessfulWriteNeedsConfirmationNotFallback() {
        var writes = 0
        let outcome = InputTailTransaction.perform(
            select: { true }, verify: { true },
            restoreOriginal: { XCTFail("Do not restore original caret after replacement"); return true },
            write: { writes += 1; return true }, restoreFinal: { false })
        XCTAssertEqual(outcome, .needsConfirmation)
        XCTAssertEqual(writes, 1)
    }

    func testSuccessfulTransactionDoesNotUseRecovery() {
        let outcome = InputTailTransaction.perform(
            select: { true }, verify: { true },
            restoreOriginal: { XCTFail("Unexpected recovery"); return false },
            write: { true }, restoreFinal: { true })
        XCTAssertEqual(outcome, .applied)
    }

    func testCodexUsesKeyboardEvenWhenItAdvertisesRangeSupport() {
        // Regression: appending worked, but an earlier-word revision selected
        // the tail, opened the format popover, then froze the session.
        for canObserve in [true, false] {
            XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.openai.codex",
                                                   canObserveRange: canObserve), .keyboard)
        }
    }

    func testRexRenderedOffsetsNeverGateStreamingOnRangeConfirmation() {
        for canObserve in [false, true] {
            XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.superlogical.rex",
                                                   canObserveRange: canObserve), .keyboard)
        }
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.superlogical.rex", webArea: true,
                                               canObserveRange: true), .finalOnly)
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "com.superlogical.rex.other",
                                               canObserveRange: true), .verifiedRange)
    }

    func testOttyPresentationRangesDoNotEnableAXRevision() {
        XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: "io.appmakes.otty",
                                               canObserveRange: true), .keyboard)
    }

    func testOtherTargetsKeepRangeVerificationWhenAvailable() {
        for bundleIdentifier in [Optional("com.google.Chrome"), Optional("com.apple.Terminal"), nil] {
            XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: bundleIdentifier,
                                                   canObserveRange: true), .verifiedRange)
            XCTAssertEqual(InputTarget.initialMode(bundleIdentifier: bundleIdentifier,
                                                   canObserveRange: false), .keyboard)
        }
    }

    func testFirstCharacterWrapMovesStartWithoutChangingOwnedText() {
        // The failure log had caret = expected + 1 after emitting one character.
        // A new display line before that character must not look like user editing.
        let range = InputRangeMatcher.range(in: "draft\n你", location: 858, text: "你", context: "draft")
        XCTAssertEqual(range?.location, 864)
        XCTAssertEqual(range?.length, 1)
    }

    func testWrapAfterLastCharacterKeepsTheRenderedCaretInTheOwnedSpan() {
        let range = InputRangeMatcher.range(in: "draft你\n", location: 858, text: "你", context: "draft")
        XCTAssertEqual(range?.location, 863)
        XCTAssertEqual(range?.length, 2)
    }

    func testWrappedTranscriptAndReflowedContextRemainVerifiable() {
        let range = InputRangeMatcher.range(in: "prefix draft你\n好吗", location: 100,
                                            text: "你好吗", context: "prefix\n draft")
        XCTAssertEqual(range?.location, 112)
        XCTAssertEqual(range?.length, 4)
    }

    func testNonBMPContextAndJoinedEmojiKeepUTF16Coordinates() {
        let range = InputRangeMatcher.range(in: "旧稿🧠\n你\n👩🏽‍💻", location: 200,
                                            text: "你👩🏽‍💻", context: "旧稿🧠")
        XCTAssertEqual(range?.location, 205)
        XCTAssertEqual(range?.length, 9)
    }

    func testDifferentOwnedTextCannotBeRevised() {
        XCTAssertNil(InputRangeMatcher.range(in: "draft你\n呀", location: 0,
                                              text: "你好", context: "draft"))
    }

    func testMatchingTextInAnotherDraftDoesNotTransferOwnership() {
        XCTAssertNil(InputRangeMatcher.range(in: "other draft你好", location: 0,
                                              text: "你好", context: "user draft"))
    }

    func testSpacesAndMissingExplicitLineBreaksAreNotSilentlyDiscarded() {
        XCTAssertNil(InputRangeMatcher.range(in: "draft你 好", location: 0,
                                              text: "你好", context: "draft"))
        XCTAssertNil(InputRangeMatcher.range(in: "draft你好", location: 0,
                                              text: "你\n好", context: "draft"))
    }

    func testEmptyTextCannotClaimAnArbitraryRange() {
        XCTAssertNil(InputRangeMatcher.range(in: "existing draft", location: 0,
                                              text: "", context: "draft"))
    }

    func testEmbeddedTerminalHostsDefaultToTerminalWhenAXLabelsMissing() {
        XCTAssertTrue(TypedTextSafety.isTerminal(bundleIdentifier: "com.todesktop.230313mzl4w4u92", labels: []))
        XCTAssertTrue(TypedTextSafety.isTerminal(bundleIdentifier: "com.microsoft.VSCode", labels: [nil, ""]))
        XCTAssertFalse(TypedTextSafety.isTerminal(bundleIdentifier: "com.microsoft.VSCode", labels: ["editor", "main.swift"]))
        XCTAssertTrue(TypedTextSafety.isTerminal(bundleIdentifier: "com.microsoft.VSCode", labels: ["Integrated Terminal"]))
    }

    func testSecureInputAndSecureFieldsAreDetected() {
        XCTAssertTrue(InputTarget.isSecureInputActive(element: nil, secureEventInput: true))
        XCTAssertFalse(InputTarget.isSecureInputActive(element: nil, secureEventInput: false))
        XCTAssertTrue(InputTarget.isSecureInputActive(element: nil, secureEventInput: false, role: "AXSecureTextField"))
        XCTAssertTrue(InputTarget.isSecureInputActive(element: nil, secureEventInput: false, subrole: "AXSecureTextField"))
        XCTAssertTrue(InputTarget.isSecureInputActive(element: nil, secureEventInput: false, protectedContent: true))
        XCTAssertFalse(InputTarget.isSecureInputActive(element: nil, secureEventInput: false, role: "AXTextField", subrole: "AXStandardWindow", protectedContent: false))
    }

    func testFocusPolicyAllowsWeakAXAndBlocksPositiveFocusLossEvidence() {
        func snap(
            window: Bool = true,
            confirmedMissingWindow: Bool = false,
            exists: Bool = true,
            role: String? = nil,
            subrole: String? = nil,
            editable: Bool? = nil,
            enabled: Bool? = true,
            valueSettable: Bool = false,
            selectedTextSettable: Bool = false,
            selectedRangeReadable: Bool = false,
            insertionPointReadable: Bool = false,
            terminal: Bool = false
        ) -> InputFocusSnapshot {
            InputFocusSnapshot(
                hasFocusedWindow: window,
                noFocusedWindowConfirmed: confirmedMissingWindow,
                elementExists: exists,
                role: role,
                subrole: subrole,
                editable: editable,
                enabled: enabled,
                valueSettable: valueSettable,
                selectedTextSettable: selectedTextSettable,
                selectedRangeReadable: selectedRangeReadable,
                insertionPointReadable: insertionPointReadable,
                isTerminalApp: terminal
            )
        }

        // Valid explicitly editable input fields.
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: kAXTextFieldRole, valueSettable: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: kAXTextAreaRole, selectedTextSettable: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: kAXComboBoxRole, editable: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: "AXSearchField", valueSettable: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: "AXGroup", editable: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: "AXWebArea", editable: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(exists: false, terminal: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: "AXGroup", terminal: true)), .editable)
        XCTAssertEqual(InputFocusPolicy.evaluate(snap(role: kAXTextAreaRole, terminal: true)), .editable)

        // P0-1: Weak-AX / missing-AX apps, spreadsheet cells, list rename, and inaccurate AXEnabled=false
        // MUST remain allowed (`.unknown` / `.editable`, never falsely blocked as focus_lost).
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(window: true, exists: false, terminal: false)).allowsTyping,
                      "Electron first session, Sublime, Zed, Qt/Flutter with focused window and nil AX element must allow typing")
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(window: false, confirmedMissingWindow: false, exists: false, terminal: false)).allowsTyping,
                      "Apps with unsupported AX window queries must not be falsely blocked")
        for weakRole in ["AXCell", "AXTable", "AXRow", "AXColumn", "AXOutline", "AXList", "AXBrowser", "AXGroup", "AXScrollArea", "AXWindow", "AXUnknown", nil] {
            XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: weakRole)).allowsTyping,
                          "Role \(weakRole ?? "nil") must not be falsely blocked")
        }
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: kAXTextFieldRole, enabled: false, valueSettable: true)).allowsTyping,
                      "Inaccurate AXEnabled=false must not override editable text field")

        // Positive evidence of focus loss / non-editable surfaces must be blocked cleanly.
        XCTAssertTrue(InputFocusPolicy.evaluate(.none).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(window: false, confirmedMissingWindow: true, exists: false, terminal: false)).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(window: false, confirmedMissingWindow: true, exists: false, terminal: true)).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: "AXButton")).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: "AXButton", terminal: true)).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: "AXMenuItem")).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: "AXStaticText")).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: "AXLink")).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: "AXToolbar")).isFocusLost)
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: "AXWebArea")).isFocusLost)
        // P2-4: Read-only selectable AXTextArea (Mail viewer / Help / transcript pane) is blocked
        // even when AXInsertionPointLineNumber is readable.
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: kAXTextAreaRole, selectedRangeReadable: true, insertionPointReadable: true)).isFocusLost)
        // Explicitly non-editable text field is blocked.
        XCTAssertTrue(InputFocusPolicy.evaluate(snap(role: kAXTextFieldRole, editable: false, valueSettable: true)).isFocusLost)
    }

    func testBusyAppAXErrorsStayUnknownAndNeverBlockTypingOrValidation() {
        let editableSnap = InputFocusSnapshot(
            hasFocusedWindow: true,
            noFocusedWindowConfirmed: false,
            elementExists: true,
            role: kAXTextAreaRole,
            subrole: nil,
            editable: true,
            enabled: true,
            valueSettable: true,
            selectedTextSettable: true,
            selectedRangeReadable: true,
            insertionPointReadable: true,
            isTerminalApp: false
        )

        // N2: Busy Electron/Xcode AX timeout (.cannotComplete) on window & element MUST stay .unknown (allowsTyping == true),
        // never falsely triggering window_changed or element_lost.
        let bothTimedOut = InputFocusPolicy.evaluateLiveQuery(
            userIntervened: false,
            activeAppMatches: true,
            hadInitialWindow: true,
            windowQuery: .error(.cannotComplete),
            hadInitialElement: true,
            requireSameElement: true,
            elementQuery: .error(.cannotComplete),
            snapshot: { XCTFail("Snapshot should not be required when element query returned transient AX error"); return .none }
        )
        XCTAssertTrue(bothTimedOut.allowsTyping && !bothTimedOut.isFocusLost,
                      "Busy app AX timeout must evaluate as .unknown and allow typing")

        // Window query timeout while focused element still matches must NOT trigger window_changed.
        let windowTimedOut = InputFocusPolicy.evaluateLiveQuery(
            userIntervened: false,
            activeAppMatches: true,
            hadInitialWindow: true,
            windowQuery: .error(.cannotComplete),
            hadInitialElement: true,
            requireSameElement: true,
            elementQuery: .value(true),
            snapshot: { editableSnap }
        )
        XCTAssertEqual(windowTimedOut, .editable)

        // Focused element query error (.cannotComplete / .apiDisabled / .attributeUnsupported) must stay .unknown.
        for error in [AXError.cannotComplete, AXError.apiDisabled, AXError.attributeUnsupported] {
            let decision = InputFocusPolicy.evaluateLiveQuery(
                userIntervened: false,
                activeAppMatches: true,
                hadInitialWindow: true,
                windowQuery: .value(true),
                hadInitialElement: true,
                requireSameElement: true,
                elementQuery: .error(error),
                snapshot: { .none }
            )
            XCTAssertTrue(decision.allowsTyping && !decision.isFocusLost,
                          "Non-.noValue AX error \(error.rawValue) must not trigger focus_lost")
        }

        // Positive evidence still blocks cleanly: different window, confirmed missing window (.noValue),
        // confirmed missing element (.noValue), or switched element in verifiedRange mode.
        XCTAssertEqual(
            InputFocusPolicy.evaluateLiveQuery(
                userIntervened: false, activeAppMatches: true,
                hadInitialWindow: true, windowQuery: .value(false),
                hadInitialElement: true, requireSameElement: true,
                elementQuery: .value(true), snapshot: { editableSnap }
            ),
            .focusLost("window_changed")
        )
        XCTAssertEqual(
            InputFocusPolicy.evaluateLiveQuery(
                userIntervened: false, activeAppMatches: true,
                hadInitialWindow: true, windowQuery: .missing,
                hadInitialElement: true, requireSameElement: true,
                elementQuery: .value(true), snapshot: { editableSnap }
            ),
            .focusLost("window_changed")
        )
        XCTAssertEqual(
            InputFocusPolicy.evaluateLiveQuery(
                userIntervened: false, activeAppMatches: true,
                hadInitialWindow: true, windowQuery: .value(true),
                hadInitialElement: true, requireSameElement: true,
                elementQuery: .missing, snapshot: { .none }
            ),
            .focusLost("element_lost")
        )
        XCTAssertEqual(
            InputFocusPolicy.evaluateLiveQuery(
                userIntervened: false, activeAppMatches: true,
                hadInitialWindow: true, windowQuery: .value(true),
                hadInitialElement: true, requireSameElement: true,
                elementQuery: .value(false), snapshot: { editableSnap }
            ),
            .focusLost("element_changed")
        )

        // Transient AX error while inspecting AXTextArea / AXWebArea settable flags stays .unknown instead of readonly_text_area.
        let busyTextArea = InputFocusSnapshot(
            hasFocusedWindow: true,
            noFocusedWindowConfirmed: false,
            elementExists: true,
            role: kAXTextAreaRole,
            subrole: nil,
            editable: nil,
            enabled: nil,
            valueSettable: false,
            selectedTextSettable: false,
            selectedRangeReadable: false,
            insertionPointReadable: false,
            isTerminalApp: false,
            transientQueryError: true
        )
        XCTAssertTrue(InputFocusPolicy.evaluate(busyTextArea).allowsTyping)
        let busyWebArea = InputFocusSnapshot(
            hasFocusedWindow: true,
            noFocusedWindowConfirmed: false,
            elementExists: true,
            role: "AXWebArea",
            subrole: nil,
            editable: nil,
            enabled: nil,
            valueSettable: false,
            selectedTextSettable: false,
            selectedRangeReadable: false,
            insertionPointReadable: false,
            isTerminalApp: false,
            transientQueryError: true
        )
        XCTAssertTrue(InputFocusPolicy.evaluate(busyWebArea).allowsTyping)

        // validate() window check ignores transient AX errors and only interrupts on confirmed change/missing.
        XCTAssertFalse(InputFocusPolicy.windowValidationInterrupted(hadInitialWindow: true, windowQuery: .error(.cannotComplete)))
        XCTAssertFalse(InputFocusPolicy.windowValidationInterrupted(hadInitialWindow: true, windowQuery: .value(true)))
        XCTAssertTrue(InputFocusPolicy.windowValidationInterrupted(hadInitialWindow: true, windowQuery: .value(false)))
        XCTAssertTrue(InputFocusPolicy.windowValidationInterrupted(hadInitialWindow: true, windowQuery: .missing))
        XCTAssertFalse(InputFocusPolicy.windowValidationInterrupted(hadInitialWindow: false, windowQuery: .missing))
    }

    func testFocusLossClipboardPolicyRespectsSwitchAndPreservesClipboardWhenOff() {
        let suiteName = "iMic.focus-loss-clipboard.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default is disabled (opt-in) so existing user clipboards are never silently overwritten.
        XCTAssertFalse(FocusLossClipboardPolicy.isEnabled(defaults: defaults))

        var clipboard = "绝不能被默认覆盖的剪贴板"
        let copiedByDefault = FocusLossClipboardPolicy.backupIfEnabled("默认不应写入剪贴板", defaults: defaults) {
            clipboard = $0
        }
        XCTAssertFalse(copiedByDefault)
        XCTAssertEqual(clipboard, "绝不能被默认覆盖的剪贴板")

        // Turning on persists and backs up retained text.
        FocusLossClipboardPolicy.setEnabled(true, defaults: defaults)
        XCTAssertTrue(FocusLossClipboardPolicy.isEnabled(defaults: defaults))
        let copiedWhenOn = FocusLossClipboardPolicy.backupIfEnabled("焦点丢失保留的文字", defaults: defaults) {
            clipboard = $0
        }
        XCTAssertTrue(copiedWhenOn)
        XCTAssertEqual(clipboard, "焦点丢失保留的文字")

        // Empty/whitespace text never overwrites clipboard even when enabled.
        let copiedEmpty = FocusLossClipboardPolicy.backupIfEnabled("   \n ", defaults: defaults) {
            clipboard = $0
        }
        XCTAssertFalse(copiedEmpty)
        XCTAssertEqual(clipboard, "焦点丢失保留的文字")

        // Turning off persists and guarantees clipboard is never touched.
        FocusLossClipboardPolicy.setEnabled(false, defaults: defaults)
        XCTAssertFalse(FocusLossClipboardPolicy.isEnabled(defaults: defaults))
        clipboard = "保持干净的剪贴板"
        let copiedWhenOff = FocusLossClipboardPolicy.backupIfEnabled("这段不应写入剪贴板", defaults: defaults) {
            clipboard = $0
        }
        XCTAssertFalse(copiedWhenOff)
        XCTAssertEqual(clipboard, "保持干净的剪贴板")
    }
}

let suite = XCTestSuite(forTestCaseClass: InputRangeTests.self)
suite.run()
guard let result = suite.testRun, result.executionCount > 0 else { fatalError("未发现输入范围行为测试") }
exit(result.totalFailureCount == 0 ? 0 : 1)
