import Foundation

/// Pure-Swift Bluetooth reconnect policy, peripheral UUID directory, and state-restoration decisions.
/// Shared by iOS `BLELinkClient` / `LinkClient`, macOS `BLEBridge`, and unit tests.
public enum BLECandidateRejectionReason: Equatable, Sendable {
    case identityMismatch
    case connectionFailed
    case disconnectedBeforeIdentity
    case serviceUnavailable
    case characteristicsUnavailable
    case identityReadFailed
    case invalidIdentity
    case downlinkMissing
    case unverifiedIdentity

    /// Only an explicit Mac UUID mismatch permanently rejects a peripheral for the current attempt.
    /// Transient radio/GATT errors during wake or background recovery remain retryable.
    public var isPermanentForSession: Bool {
        self == .identityMismatch
    }
}

public enum BLERestoredPeripheralState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
}

public enum BLERestoredPeripheralAction: Equatable, Sendable {
    /// Already connected and subscribed before process eviction: must unsubscribe and
    /// re-subscribe after identity verification so Mac BLEBridge opens a clean loopback TCP session.
    case resubscribeAndVerify
    /// Connected at GATT level without active notification: discover services/characteristics and verify.
    case discoverAndVerify
    /// Pending OS-level connect is already in flight.
    case keepPendingConnect
    /// Disconnected peripheral restored by CoreBluetooth: issue pending connect.
    case reconnect
}

public enum BLEReconnectPolicy {
    public static let restoreIdentifier = "art.malette.imic.ble.central.v1"
    public static let peripheralCacheKey = "imic.blePeripheralIDs"
    public static let foregroundConnectTimeout: TimeInterval = 12
    public static let foregroundIdleProbeTimeout: TimeInterval = 2.0
    public static let foregroundQueuedProbeTimeout: TimeInterval = 10.0
    public static let foregroundPongTimeout: TimeInterval = 1.5
    public static let fastBLEFallbackDelay: TimeInterval = 0.25
    public static let standardBLEFallbackDelay: TimeInterval = 3.0
    public static let transientRetryDelay: TimeInterval = 0.5
    public static let directConnectGrace: TimeInterval = 0.4
    public static let maxBackgroundFastReconnects = 4
    public static let maxBackgroundPeripheralTransientFailures = 3
    public static let bridgeDrainTimeout: TimeInterval = 2.0
    public static let bridgeMaxSessions = 4
    public static let bridgeAdvertisingRetryDelay: TimeInterval = 2.0
    public static let bridgeMaxAdvertisingRetries = 5

    public static func fallbackDelay(preferFastBLE: Bool, forceBLE: Bool) -> TimeInterval {
        if forceBLE { return 0 }
        return preferFastBLE ? fastBLEFallbackDelay : standardBLEFallbackDelay
    }

    public static func probeInitialTimeout(hasQueuedBacklog: Bool) -> TimeInterval {
        hasQueuedBacklog ? foregroundQueuedProbeTimeout : foregroundIdleProbeTimeout
    }

    public static func shouldKeepPersistentBLEInBackground(
        wasUsingBLE: Bool,
        lastTransportWasBLE: Bool,
        forceBLE: Bool,
        hasPairedBLECandidate: Bool
    ) -> Bool {
        hasPairedBLECandidate && (forceBLE || wasUsingBLE || lastTransportWasBLE)
    }

    /// Bounds consecutive background reconnect attempts so a broken peer (e.g. Mac waking
    /// with no loopback listener yet) cannot spin CoreBluetooth in a tight battery-draining loop.
    public static func shouldReengageBLEInBackground(
        consecutiveBackgroundLosses: Int,
        retryable: Bool,
        hasPairedBLECandidate: Bool
    ) -> Bool {
        retryable && hasPairedBLECandidate && consecutiveBackgroundLosses < maxBackgroundFastReconnects
    }

    public static func restoredPeripheralAction(
        state: BLERestoredPeripheralState,
        downlinkNotifying: Bool
    ) -> BLERestoredPeripheralAction {
        switch state {
        case .connected:
            return downlinkNotifying ? .resubscribeAndVerify : .discoverAndVerify
        case .connecting:
            return .keepPendingConnect
        case .disconnected:
            return .reconnect
        }
    }
}

/// Persists `macID -> CBPeripheral.identifier` mappings so CoreBluetooth can use
/// `retrievePeripherals(withIdentifiers:)` + pending `connect(peripheral)` for fast
/// foreground reconnects and native iOS background wakeups.
public struct BLEPeripheralDirectory {
    private let defaults: UserDefaults
    private let key: String
    private static let maxEntries = 32

    public init(defaults: UserDefaults = .standard, key: String = BLEReconnectPolicy.peripheralCacheKey) {
        self.defaults = defaults
        self.key = key
    }

    public func allMappings() -> [String: String] {
        let raw = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        var clean: [String: String] = [:]
        for (macID, peripheralID) in raw {
            guard let normalizedMac = UUID(uuidString: macID)?.uuidString,
                  let normalizedPeripheral = UUID(uuidString: peripheralID)?.uuidString else { continue }
            clean[normalizedMac] = normalizedPeripheral
        }
        return clean
    }

    public func remember(peripheralID: UUID, for macID: UUID) {
        var map = allMappings()
        let macKey = macID.uuidString
        let peripheralValue = peripheralID.uuidString
        // A rotated peripheral UUID belongs to at most one Mac identity at a time.
        for (existingMac, existingPeripheral) in map where existingPeripheral == peripheralValue && existingMac != macKey {
            map.removeValue(forKey: existingMac)
        }
        map[macKey] = peripheralValue
        if map.count > Self.maxEntries {
            let overflow = map.keys.sorted().filter { $0 != macKey }.prefix(map.count - Self.maxEntries)
            for oldKey in overflow { map.removeValue(forKey: oldKey) }
        }
        defaults.set(map, forKey: key)
    }

    public func forget(macID: String) {
        var map = allMappings()
        let normalized = UUID(uuidString: macID)?.uuidString ?? macID
        map.removeValue(forKey: normalized)
        map.removeValue(forKey: macID)
        defaults.set(map, forKey: key)
    }

    public func peripheralIDs(for acceptedMacIDs: [UUID], excluding rejected: Set<UUID> = []) -> [UUID] {
        let map = allMappings()
        var result: [UUID] = []
        var seen: Set<UUID> = []
        for macID in acceptedMacIDs {
            guard let raw = map[macID.uuidString],
                  let peripheralID = UUID(uuidString: raw),
                  !rejected.contains(peripheralID),
                  seen.insert(peripheralID).inserted else { continue }
            result.append(peripheralID)
        }
        return result
    }
}
