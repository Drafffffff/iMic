// Appended only to a temporary copy of LinkClient.swift by scripts/test-ble-reconnect.sh.
extension LinkClient {
    func bleTestConfigurePairedTarget(macID: String, name: String) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.running = true
                self.preferredMacID = macID
                self.currentMacID = macID
                self.currentMacName = name
                self.knownNames[macID] = name
                self.autoConnectPaused = false
                self.manualSelection = false
                self.forgottenMacIDs.remove(macID)
                self.rejectedPairingIDs.remove(macID)
                self.attemptedThisRound.removeAll()
                continuation.resume()
            }
        }
    }

    func bleTestSimulateReadyBLE(macID: String) async -> (ble: BLELinkClient, token: UInt64) {
        await withCheckedContinuation { continuation in
            queue.async {
                let ble = self.ensureBLEClientLocked()
                self.bleSessionGeneration &+= 1
                let token = self.bleSessionGeneration
                self.usingBLE = true
                self.ready = true
                self.lastSuccessfulTransport = .bluetooth
                self.bleSelectedMacID = macID
                self.currentMacID = macID
                self.preferredMacID = macID
                self.reconnectAttempts = 3 // High backoff count that previously triggered deadlock
                continuation.resume(returning: (ble, token))
            }
        }
    }

    func bleTestFireCallbackLoss(_ ble: BLELinkClient, token: UInt64, retryable: Bool = true) async {
        ble.onLost?(token, retryable)
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    func bleTestSimulateReadyNetwork(macID: String) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.usingBLE = false
                self.ready = false
                self.lastSuccessfulTransport = .network
                self.currentMacID = macID
                self.preferredMacID = macID
                continuation.resume()
            }
        }
    }

    func bleTestTriggerLoss(_ ble: BLELinkClient, retryable: Bool = true) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.bleLost(ble, retryable: retryable)
                continuation.resume()
            }
        }
    }

    func bleTestTriggerBackgroundDisconnectedAfterBLE() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.ready = false
                self.usingBLE = false
                self.connection = nil
                self.lastSuccessfulTransport = .bluetooth
                self.foregroundRestartEpoch = nil
                continuation.resume()
            }
        }
        enterBackground()
    }

    func bleTestSnapshot() async -> (usingBLE: Bool, ready: Bool, attempted: Set<String>, hasReconnectWork: Bool, hasFallbackWork: Bool, probing: Bool, lastTransport: Transport?) {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: (
                    self.usingBLE,
                    self.ready,
                    self.attemptedThisRound,
                    self.reconnectWork != nil,
                    self.bleFallbackWork != nil,
                    self.foregroundProbe != nil,
                    self.lastSuccessfulTransport
                ))
            }
        }
    }

    func bleTestStop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.running = false
                self.browser?.cancel()
                self.browser = nil
                self.graceWork?.cancel()
                self.graceWork = nil
                self.closeConnectionLocked()
                continuation.resume()
            }
        }
    }
}
