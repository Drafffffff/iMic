import XCTest
@testable import iMicLink

final class BLEReconnectTests: XCTestCase {
    func testFallbackDelayPrioritizesRecentBLEWithoutBreakingWiFiFirst() {
        XCTAssertEqual(BLEReconnectPolicy.fallbackDelay(preferFastBLE: false, forceBLE: false), 3.0)
        XCTAssertEqual(BLEReconnectPolicy.fallbackDelay(preferFastBLE: true, forceBLE: false), 0.25)
        XCTAssertEqual(BLEReconnectPolicy.fallbackDelay(preferFastBLE: false, forceBLE: true), 0)
        XCTAssertEqual(BLEReconnectPolicy.fallbackDelay(preferFastBLE: true, forceBLE: true), 0)
    }

    func testProbeInitialTimeoutUsesTightDeadlineWhenIdleAndLongerWhenQueued() {
        XCTAssertEqual(BLEReconnectPolicy.probeInitialTimeout(hasQueuedBacklog: false), 2.0)
        XCTAssertEqual(BLEReconnectPolicy.probeInitialTimeout(hasQueuedBacklog: true), 10.0)
    }

    func testOnlyIdentityMismatchIsPermanentlyRejectedForSession() {
        XCTAssertTrue(BLECandidateRejectionReason.identityMismatch.isPermanentForSession)
        for transient: BLECandidateRejectionReason in [
            .connectionFailed,
            .disconnectedBeforeIdentity,
            .serviceUnavailable,
            .characteristicsUnavailable,
            .identityReadFailed,
            .invalidIdentity,
            .downlinkMissing,
            .unverifiedIdentity
        ] {
            XCTAssertFalse(transient.isPermanentForSession, "\(transient) must remain retryable")
        }
    }

    func testBackgroundPersistenceEngagesOnlyForPairedBLEContext() {
        XCTAssertFalse(BLEReconnectPolicy.shouldKeepPersistentBLEInBackground(
            wasUsingBLE: false, lastTransportWasBLE: false, forceBLE: false, hasPairedBLECandidate: true))
        XCTAssertFalse(BLEReconnectPolicy.shouldKeepPersistentBLEInBackground(
            wasUsingBLE: true, lastTransportWasBLE: true, forceBLE: true, hasPairedBLECandidate: false))
        XCTAssertTrue(BLEReconnectPolicy.shouldKeepPersistentBLEInBackground(
            wasUsingBLE: true, lastTransportWasBLE: false, forceBLE: false, hasPairedBLECandidate: true))
        XCTAssertTrue(BLEReconnectPolicy.shouldKeepPersistentBLEInBackground(
            wasUsingBLE: false, lastTransportWasBLE: true, forceBLE: false, hasPairedBLECandidate: true))
        XCTAssertTrue(BLEReconnectPolicy.shouldKeepPersistentBLEInBackground(
            wasUsingBLE: false, lastTransportWasBLE: false, forceBLE: true, hasPairedBLECandidate: true))
    }

    func testBackgroundReengagementCapsConsecutiveLossesToPreventTightLoop() {
        for losses in 0..<BLEReconnectPolicy.maxBackgroundFastReconnects {
            XCTAssertTrue(BLEReconnectPolicy.shouldReengageBLEInBackground(
                consecutiveBackgroundLosses: losses, retryable: true, hasPairedBLECandidate: true))
        }
        XCTAssertFalse(BLEReconnectPolicy.shouldReengageBLEInBackground(
            consecutiveBackgroundLosses: BLEReconnectPolicy.maxBackgroundFastReconnects,
            retryable: true, hasPairedBLECandidate: true))
        XCTAssertFalse(BLEReconnectPolicy.shouldReengageBLEInBackground(
            consecutiveBackgroundLosses: 0, retryable: false, hasPairedBLECandidate: true))
        XCTAssertFalse(BLEReconnectPolicy.shouldReengageBLEInBackground(
            consecutiveBackgroundLosses: 0, retryable: true, hasPairedBLECandidate: false))
    }

    func testRestoredPeripheralActionForcesResubscribeWhenAlreadyNotifying() {
        XCTAssertEqual(
            BLEReconnectPolicy.restoredPeripheralAction(state: .connected, downlinkNotifying: true),
            .resubscribeAndVerify
        )
        XCTAssertEqual(
            BLEReconnectPolicy.restoredPeripheralAction(state: .connected, downlinkNotifying: false),
            .discoverAndVerify
        )
        XCTAssertEqual(
            BLEReconnectPolicy.restoredPeripheralAction(state: .connecting, downlinkNotifying: false),
            .keepPendingConnect
        )
        XCTAssertEqual(
            BLEReconnectPolicy.restoredPeripheralAction(state: .disconnected, downlinkNotifying: false),
            .reconnect
        )
    }

    func testPeripheralDirectoryPersistsOrdersReassignsAndForgets() {
        let suiteName = "imic.ble.directory.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let directory = BLEPeripheralDirectory(defaults: defaults, key: "test.ble.map")
        let macA = UUID()
        let macB = UUID()
        let periphA = UUID()
        let periphB = UUID()

        directory.remember(peripheralID: periphA, for: macA)
        directory.remember(peripheralID: periphB, for: macB)
        XCTAssertEqual(directory.peripheralIDs(for: [macB, macA]), [periphB, periphA])
        XCTAssertEqual(directory.peripheralIDs(for: [macB, macA], excluding: [periphB]), [periphA])

        // If peripheral UUID rotates onto macA, macB must no longer hold a stale duplicate pointing to periphB.
        directory.remember(peripheralID: periphB, for: macA)
        XCTAssertEqual(directory.peripheralIDs(for: [macA]), [periphB])
        XCTAssertEqual(directory.peripheralIDs(for: [macB]), [])

        directory.forget(macID: macA.uuidString)
        XCTAssertEqual(directory.peripheralIDs(for: [macA]), [])

        // Corrupted entries are ignored safely.
        defaults.set(["not-a-uuid": periphA.uuidString, macA.uuidString: "bad-periph"], forKey: "test.ble.map")
        XCTAssertTrue(directory.allMappings().isEmpty)
    }
}
