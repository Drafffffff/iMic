import Foundation
import Darwin

setbuf(stdout, nil)

struct TestFailure: Error { let message: String }
func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(message: message) }
}
@MainActor func until(_ description: String, timeout: Double = 4, _ condition: () async -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !(await condition()) {
        try require(ProcessInfo.processInfo.systemUptime < deadline, "Timed out: \(description)")
        try await Task.sleep(for: .milliseconds(15))
    }
}

Task { @MainActor in
    let keys = [
        "imic.deviceID", "imic.preferredMacID", "imic.macNames",
        "imic.macLastConnected", "imic.lastConnectedMacID",
        "imic.forgottenMacIDs", "imic.requiresMacSelection",
        BLEReconnectPolicy.peripheralCacheKey
    ]
    let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
    let macID = UUID().uuidString
    let macUUID = UUID(uuidString: macID)!
    let periphUUID = UUID()
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("imic-ble-test-\(UUID().uuidString)")
    var exitCode: Int32 = 0

    defer {
        TokenStore.delete(for: macID)
        for (key, value) in zip(keys, saved) {
            if let value { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: tempDir)
        let result = exitCode
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { exit(result) }
    }

    do {
        for key in ["imic.lastConnectedMacID", "imic.forgottenMacIDs", "imic.requiresMacSelection", BLEReconnectPolicy.peripheralCacheKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.set(macID, forKey: "imic.preferredMacID")
        UserDefaults.standard.set([macID: "Studio Mac"], forKey: "imic.macNames")
        try require(TokenStore.save(Data(repeating: 0x5A, count: 32), for: macID), "Failed to seed paired token")

        // 1. Background BLE loss immediately re-engages persistent CoreBluetooth reconnect (no timer dependency),
        //    and caps consecutive rapid background losses to prevent a tight reconnect loop.
        let bgClient = LinkClient()
        await bgClient.bleTestConfigurePairedTarget(macID: macID, name: "Studio Mac")
        let (ble1, token1) = await bgClient.bleTestSimulateReadyBLE(macID: macID)
        bgClient.enterBackground()
        await bgClient.bleTestFireCallbackLoss(ble1, token: token1, retryable: true)
        try await until("background BLE loss re-engages persistent BLE without timer backoff", timeout: 2) {
            let snap = await bgClient.bleTestSnapshot()
            return snap.usingBLE && snap.attempted.isEmpty
        }
        print("PASS background BLE loss immediately re-engages persistent BLE")

        // Repeated background losses hit maxBackgroundFastReconnects cap and back off instead of looping forever.
        for _ in 0..<BLEReconnectPolicy.maxBackgroundFastReconnects {
            await bgClient.bleTestTriggerLoss(ble1, retryable: true)
        }
        try await until("excessive consecutive background BLE losses stop tight-loop re-engagement", timeout: 2) {
            let snap = await bgClient.bleTestSnapshot()
            return !snap.usingBLE
        }
        print("PASS background BLE loss caps consecutive rapid re-engagements")
        await bgClient.bleTestStop()

        // 1b. Stale BLE callback token from an older session cannot disrupt a newer BLE session (generation guard).
        let genClient = LinkClient()
        await genClient.bleTestConfigurePairedTarget(macID: macID, name: "Studio Mac")
        let (genBLE, oldToken) = await genClient.bleTestSimulateReadyBLE(macID: macID)
        let (_, newToken) = await genClient.bleTestSimulateReadyBLE(macID: macID)
        try require(newToken == oldToken + 1, "Expected generation token to advance")
        await genClient.bleTestFireCallbackLoss(genBLE, token: oldToken, retryable: true)
        let genSnap = await genClient.bleTestSnapshot()
        try require(genSnap.usingBLE && genSnap.ready, "Stale token onLost must not disrupt active BLE session")
        print("PASS stale BLE callback token is ignored by generation guard")
        await genClient.bleTestStop()

        // 2. Foreground BLE loss with high reconnectAttempts does NOT deadlock via attemptedThisRound.
        let fgLossClient = LinkClient()
        await fgLossClient.bleTestConfigurePairedTarget(macID: macID, name: "Studio Mac")
        let (ble2, _) = await fgLossClient.bleTestSimulateReadyBLE(macID: macID)
        await fgLossClient.bleTestTriggerLoss(ble2, retryable: true)
        try await until("foreground BLE loss schedules reconnect without poisoning attemptedThisRound", timeout: 2) {
            let snap = await fgLossClient.bleTestSnapshot()
            return snap.attempted.isEmpty && (snap.hasReconnectWork || snap.usingBLE)
        }
        print("PASS foreground BLE loss avoids attemptedThisRound deadlock")
        await fgLossClient.bleTestStop()

        // 3. Entering background while disconnected after BLE engages persistent BLE; after Wi-Fi does NOT.
        let bgResumeClient = LinkClient()
        await bgResumeClient.bleTestConfigurePairedTarget(macID: macID, name: "Studio Mac")
        await bgResumeClient.bleTestSimulateReadyNetwork(macID: macID)
        bgResumeClient.enterBackground()
        try await Task.sleep(for: .milliseconds(100))
        let wifiSnap = await bgResumeClient.bleTestSnapshot()
        try require(!wifiSnap.usingBLE, "Wi-Fi mode should not spuriously start BLE on backgrounding")

        bgResumeClient.activate()
        await bgResumeClient.bleTestTriggerBackgroundDisconnectedAfterBLE()
        try await until("disconnected BLE mode engages persistent BLE on backgrounding", timeout: 2) {
            await bgResumeClient.bleTestSnapshot().usingBLE
        }
        print("PASS background entry engages persistent BLE only for BLE mode")
        await bgResumeClient.bleTestStop()

        // 4. Idle BLE foreground probe times out in ~2s (not 10s!) and recovers with fast BLE fallback.
        let probeClient = LinkClient()
        await probeClient.bleTestConfigurePairedTarget(macID: macID, name: "Studio Mac")
        _ = await probeClient.bleTestSimulateReadyBLE(macID: macID)
        probeClient.enterBackground()
        let started = ProcessInfo.processInfo.systemUptime
        probeClient.activate()
        try await until("idle dead BLE probe fails quickly (~2s) and triggers fast BLE recovery", timeout: 4.0) {
            let snap = await probeClient.bleTestSnapshot()
            return !snap.ready && !snap.probing && (snap.usingBLE || snap.hasFallbackWork)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        try require(elapsed < 3.5, "Idle BLE probe took too long (\(elapsed)s); expected ~2.0s instead of 10s")
        print("PASS idle dead BLE foreground probe timed out in \(Int(elapsed * 1000))ms and triggered fast recovery")
        await probeClient.bleTestStop()

        // 5. forgetMac clears persisted BLE peripheral UUID cache and lastSuccessfulTransport.
        let dir = BLEPeripheralDirectory()
        dir.remember(peripheralID: periphUUID, for: macUUID)
        try require(dir.peripheralIDs(for: [macUUID]) == [periphUUID], "Peripheral cache did not store UUID")
        let forgetClient = LinkClient()
        await forgetClient.bleTestConfigurePairedTarget(macID: macID, name: "Studio Mac")
        _ = await forgetClient.bleTestSimulateReadyBLE(macID: macID)
        forgetClient.forgetMac(id: macID)
        try await until("forgetMac wipes BLE peripheral cache and transport history", timeout: 2) {
            let snap = await forgetClient.bleTestSnapshot()
            return dir.peripheralIDs(for: [macUUID]).isEmpty && snap.lastTransport == nil
        }
        print("PASS forgetMac clears BLE peripheral UUID cache")
        await forgetClient.bleTestStop()

        // 6. Mac LinkServer + BLEBridge sleep/wake hooks and dynamic portProvider run cleanly.
        let store = PairingStore(directory: tempDir)
        let server = LinkServer(store: store, port: 0)
        server.start()
        let bridge = BLEBridge(portProvider: { server.localPort }, macID: store.macID)
        bridge.start()
        try await Task.sleep(for: .milliseconds(150))
        bridge.handleSystemWillSleep()
        server.handleSystemDidWake()
        bridge.handleSystemDidWake()
        bridge.handleScreenDidWake()
        try await Task.sleep(for: .milliseconds(150))
        bridge.stop()
        server.stop()
        print("PASS Mac LinkServer and BLEBridge sleep/wake lifecycle hooks clean")

        print("ALL 8 BLE reconnect lifecycle regressions PASSED")
    } catch {
        fputs("FAIL \(error)\n", stderr)
        exitCode = 1
    }
}
dispatchMain()
