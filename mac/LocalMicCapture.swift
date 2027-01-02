import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Accumulates 16kHz Mono PCM16 bytes and slices them into exact fixed-size frames
/// (default: 320 samples = 640 bytes = 20ms, matching `IMicLink.frameSamples`).
struct PCMFrameChunker {
    let frameBytes: Int
    /// Backed by `[UInt8]` (0-based indices guaranteed after `removeFirst`) rather than `Data`,
    /// because `Data` is its own slice and `Data.removeFirst(_:)` advances `startIndex` away
    /// from 0, which causes `buffer[0..<frameBytes]` to trap with EXC_BREAKPOINT on the next append.
    private var buffer: [UInt8] = []

    init(frameSamples: Int = IMicLink.frameSamples) {
        precondition(frameSamples > 0)
        self.frameBytes = frameSamples * 2
    }

    var bufferedByteCount: Int { buffer.count }

    mutating func append(_ pcm: Data) -> [Data] {
        guard !pcm.isEmpty else { return [] }
        buffer.append(contentsOf: pcm)
        var frames: [Data] = []
        var offset = 0
        while buffer.count - offset >= frameBytes {
            frames.append(Data(buffer[offset..<(offset + frameBytes)]))
            offset += frameBytes
        }
        if offset > 0 {
            if offset == buffer.count {
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.removeFirst(offset)
            }
        }
        return frames
    }

    /// Flushes any remaining complete Int16 samples at session end.
    mutating func flush() -> Data? {
        let evenCount = buffer.count - (buffer.count % 2)
        defer { buffer.removeAll(keepingCapacity: false) }
        guard evenCount > 0 else { return nil }
        return Data(buffer.prefix(evenCount))
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }
}

struct MacAudioInputDevice: Equatable, Hashable, Identifiable {
    /// CoreAudio persistent device UID (`kAudioDevicePropertyDeviceUID`).
    let id: String
    /// Runtime CoreAudio `AudioDeviceID`.
    let deviceID: AudioDeviceID
    let name: String
    let isSystemDefault: Bool
    let inputChannels: Int

    var uid: String { id }

    init(id: String, deviceID: AudioDeviceID, name: String, isSystemDefault: Bool, inputChannels: Int) {
        self.id = id
        self.deviceID = deviceID
        self.name = name
        self.isSystemDefault = isSystemDefault
        self.inputChannels = inputChannels
    }

    init(uid: String, name: String) {
        self.id = uid
        self.deviceID = kAudioObjectUnknown
        self.name = name
        self.isSystemDefault = true
        self.inputChannels = 1
    }
}

/// Main-thread snapshot shared by the menu, settings and local capture.
/// An empty list and a missing default are valid cached results.
struct MicInputSnapshot {
    let permission: AVAuthorizationStatus
    let devices: [MacAudioInputDevice]
    let defaultID: AudioDeviceID?
}

enum MicPermissionStatus: Equatable {
    case authorized
    case notDetermined
    case denied
    case restricted
}

enum LocalMicError: Error, Equatable {
    case permissionDenied
    case permissionPending
    case noInputDevice
    case unsupportedFormat
    case engineStartFailed(String)
    case configurationChanged

    var code: String {
        switch self {
        case .permissionDenied: return "mic_permission"
        case .permissionPending: return "mic_permission_pending"
        case .noInputDevice: return "no_input_device"
        case .unsupportedFormat: return "unsupported_format"
        case .engineStartFailed: return "mic_start_failed"
        case .configurationChanged: return "mic_config_changed"
        }
    }

    var localizedMessage: String {
        switch self {
        case .permissionDenied, .permissionPending:
            return VoiceStrings.text("Microphone permission required for Mac direct recording")
        case .noInputDevice:
            return VoiceStrings.text("No available microphone detected on this Mac")
        case .unsupportedFormat, .engineStartFailed:
            return VoiceStrings.text("Could not start Mac microphone capture")
        case .configurationChanged:
            return VoiceStrings.text("Mac audio device changed. Recording was canceled.")
        }
    }
}

enum LocalMicPreferences {
    static let selectedDeviceUIDKey = "localMic.selectedDeviceUID"
    static let enabledKey = "localMic.enabled"

    /// `nil` means follow the macOS system default input device.
    static func selectedDeviceUID(in defaults: UserDefaults = MacPreferences.defaults) -> String? {
        guard let value = defaults.string(forKey: selectedDeviceUIDKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    static func setSelectedDeviceUID(_ uid: String?, in defaults: UserDefaults = MacPreferences.defaults) {
        let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            defaults.removeObject(forKey: selectedDeviceUIDKey)
        } else {
            defaults.set(trimmed, forKey: selectedDeviceUIDKey)
        }
        NotificationCenter.default.post(name: LocalMicCapture.devicesDidChangeNotification, object: nil)
    }

    static func isEnabled(in defaults: UserDefaults = MacPreferences.defaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = MacPreferences.defaults) {
        defaults.set(enabled, forKey: enabledKey)
    }
}

struct LocalMicAudioFormatDescriptor: Equatable {
    let sampleRate: Double
    let channelCount: UInt32

    var isValid: Bool { sampleRate > 0 && channelCount > 0 }

    init(sampleRate: Double, channelCount: UInt32) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }

    init(_ format: AVAudioFormat) {
        self.sampleRate = format.sampleRate
        self.channelCount = format.channelCount
    }
}

enum LocalMicConfigChangeAction: Equatable {
    /// Spurious or no-op CoreAudio notification while capture is still running on the same device & format.
    case ignore
    /// Smoothly rebind tap / converter (and restart engine if CoreAudio paused it) on the resolved device.
    case recoverInPlace(deviceID: AudioDeviceID, deviceUID: String)
    /// Input device is unplugged / unavailable or recovery attempts are exhausted.
    case abort
}

/// Deterministic decision policy for `AVAudioEngineConfigurationChange` during live capture.
enum LocalMicConfigChangePolicy {
    static let maxRecoveryAttempts = 3
    static let startupGraceSeconds: TimeInterval = 1.5

    static func decide(
        pinnedDeviceUID: String?,
        activeDeviceUID: String?,
        activeDeviceID: AudioDeviceID,
        activeFormat: LocalMicAudioFormatDescriptor,
        availableDevices: [MacAudioInputDevice],
        defaultDeviceID: AudioDeviceID?,
        engineRunning: Bool,
        currentFormat: LocalMicAudioFormatDescriptor?,
        elapsedSinceStart: TimeInterval,
        recoveryAttempts: Int
    ) -> LocalMicConfigChangeAction {
        let resolvedDevice: MacAudioInputDevice?
        if let pinned = pinnedDeviceUID, !pinned.isEmpty {
            resolvedDevice = availableDevices.first { $0.id == pinned }
        } else if let defID = defaultDeviceID,
                  let defDev = availableDevices.first(where: { $0.deviceID == defID }) {
            resolvedDevice = defDev
        } else if let activeUID = activeDeviceUID,
                  let sameDev = availableDevices.first(where: { $0.id == activeUID }) {
            resolvedDevice = sameDev
        } else {
            resolvedDevice = nil
        }

        guard let target = resolvedDevice else {
            return .abort
        }

        let sameUID = (activeDeviceUID != nil && target.id == activeDeviceUID)
            || (activeDeviceUID == nil && target.deviceID == activeDeviceID)
        let formatUnchanged = (currentFormat == activeFormat)

        // Spurious notification (e.g. startup HAL negotiation or unrelated output route change)
        // when the input device, format, and running state did not actually break.
        if sameUID && engineRunning && formatUnchanged {
            return .ignore
        }

        guard recoveryAttempts < maxRecoveryAttempts else {
            return .abort
        }

        // Same device UID (sample rate negotiation / buffer size adjustment / CoreAudio auto-pause)
        // OR startup grace window (e.g. Bluetooth HFP / Continuity mic activating on start):
        // smoothly re-install the tap and keep recording.
        if sameUID || elapsedSinceStart <= startupGraceSeconds {
            return .recoverInPlace(deviceID: target.deviceID, deviceUID: target.id)
        }

        // System Default switched after startup: if the previously active device is gone and
        // no replacement exists we already aborted above; if a valid default device is available,
        // recover onto it unless the previous device was explicitly pinned (handled above).
        return .recoverInPlace(deviceID: target.deviceID, deviceUID: target.id)
    }
}

/// Captures 16kHz Mono PCM16 audio directly from a Mac input device using `AVAudioEngine`.
/// Conforms to `VoiceAudioInputAdapter` so `VoiceSessionCoordinator` can stop it immediately
/// on conflict (`source_busy`) or abort.
final class LocalMicCapture: VoiceAudioInputAdapter {
    static let devicesDidChangeNotification = Notification.Name("VoxChordLocalMicDevicesDidChange")

    let source: VoiceSource = .macBuiltIn

    private static let targetFormat: AVAudioFormat = {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(IMicLink.sampleRate),
            channels: 1,
            interleaved: true
        )!
    }()

    private let audioQueue = DispatchQueue(label: "imic.local.mic.capture", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var chunker = PCMFrameChunker(frameSamples: IMicLink.frameSamples)
    private var configChangeObserver: NSObjectProtocol?
    private var devicesListenerInstalled = false
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var activeToken: VoiceSessionToken?
    private var generation: UInt64 = 0
    private var tapVersion: UInt64 = 0
    private var pinnedDeviceUID: String?
    private var activeDeviceUID: String?
    private var activeDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var activeFormat = LocalMicAudioFormatDescriptor(sampleRate: 0, channelCount: 0)
    private var captureStartedAt: Date = .distantPast
    private var recoveryAttempts = 0
    private var isRecovering = false
    private var pendingRecoveryWork: DispatchWorkItem?
    private(set) var isCapturing = false

    /// Delivered on the main queue for every 20ms (320-sample) 16kHz Mono PCM16 frame.
    var onPCMFrame: ((VoiceSessionToken, Data) -> Void)?
    /// Delivered on the main queue if capture fails mid-session (e.g. hardware route change).
    var onCaptureError: ((VoiceSessionToken, LocalMicError) -> Void)?
    /// Delivered on the main queue when `forceStop(reason:)` is invoked by the coordinator.
    var onForceStopped: ((VoiceSessionRejectionReason) -> Void)?

    init() {
        installCoreAudioListeners()
    }

    deinit {
        removeCoreAudioListeners()
        stop(flushTail: false)
    }

    // MARK: - Permissions

    static func permissionStatus() -> MicPermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    static func requestPermission(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }

    // MARK: - CoreAudio Device Enumeration & Selection

    private var cachedInputs: MicInputSnapshot?

    func inputSnapshot(refresh: Bool = false, load: () -> MicInputSnapshot = LocalMicCapture.readInputs) -> MicInputSnapshot {
        if !refresh, let cachedInputs { return cachedInputs }
        let inputs = load()
        cachedInputs = inputs
        return inputs
    }

    private static func readInputs() -> MicInputSnapshot {
        let defaultID = defaultInputDeviceID()
        return MicInputSnapshot(permission: AVCaptureDevice.authorizationStatus(for: .audio),
                                devices: availableInputDevices(defaultID: defaultID), defaultID: defaultID)
    }

    static func availableInputDevices(defaultID: AudioDeviceID? = defaultInputDeviceID()) -> [MacAudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        var devices: [MacAudioInputDevice] = []
        for deviceID in deviceIDs {
            let channels = inputChannelCount(for: deviceID)
            guard channels > 0 else { continue }
            guard let uid = stringProperty(kAudioDevicePropertyDeviceUID, deviceID: deviceID),
                  !uid.isEmpty else { continue }
            let name = stringProperty(kAudioObjectPropertyName, deviceID: deviceID) ?? uid
            devices.append(MacAudioInputDevice(
                id: uid,
                deviceID: deviceID,
                name: name,
                isSystemDefault: deviceID == defaultID,
                inputChannels: channels
            ))
        }
        return devices.sorted { lhs, rhs in
            if lhs.isSystemDefault != rhs.isSystemDefault { return lhs.isSystemDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    /// Resolves a persisted device UID to a live `AudioDeviceID`, falling back to the system default.
    static func resolveInputDeviceID(forUID uid: String?) -> AudioDeviceID? {
        resolveInputDevice(forUID: uid)?.deviceID
    }

    static func resolveInputDevice(forUID uid: String?, inputs: MicInputSnapshot = readInputs()) -> (deviceID: AudioDeviceID, uid: String?)? {
        let devices = inputs.devices
        if let uid, !uid.isEmpty,
           let matched = devices.first(where: { $0.id == uid }) {
            return (matched.deviceID, matched.id)
        }
        guard let defaultID = inputs.defaultID else { return nil }
        let defaultUID = devices.first(where: { $0.deviceID == defaultID })?.id
            ?? stringProperty(kAudioDevicePropertyDeviceUID, deviceID: defaultID)
        return (defaultID, defaultUID)
    }

    private static func currentInputAudioUnitDeviceID(_ audioUnit: AudioUnit) -> AudioDeviceID? {
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            &size
        )
        return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, raw) == noErr else {
            return 0
        }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfString) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let value = cfString?.takeRetainedValue() else { return nil }
        return value as String
    }

    // MARK: - Capture Lifecycle

    @discardableResult
    func start(
        token: VoiceSessionToken,
        deviceUID: String? = LocalMicPreferences.selectedDeviceUID()
    ) -> Result<Void, LocalMicError> {
        let inputs = inputSnapshot(refresh: true)
        switch inputs.permission {
        case .authorized:
            break
        case .notDetermined:
            Self.requestPermission { _ in
                NotificationCenter.default.post(name: Self.devicesDidChangeNotification, object: nil)
            }
            return .failure(.permissionPending)
        default:
            return .failure(.permissionDenied)
        }

        if isCapturing {
            stop(flushTail: false)
        }

        guard let resolved = Self.resolveInputDevice(forUID: deviceUID, inputs: inputs) else {
            return .failure(.noInputDevice)
        }
        let targetDeviceID = resolved.deviceID

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode

        // Only set kAudioOutputUnitProperty_CurrentDevice when targeting an explicit non-default device
        // that differs from the AudioUnit's current device; calling AudioUnitSetProperty unnecessarily on
        // the default device triggers spurious AVAudioEngineConfigurationChange notifications right at start.
        if let uid = deviceUID, !uid.isEmpty, let audioUnit = inputNode.audioUnit {
            let currentID = Self.currentInputAudioUnitDeviceID(audioUnit)
            if currentID != targetDeviceID {
                var mutableDeviceID = targetDeviceID
                let setStatus = AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &mutableDeviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
                if setStatus != noErr {
                    IMicLog.write("mac.localmic", "set current device failed status=\(setStatus) deviceID=\(targetDeviceID)")
                }
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            return .failure(.unsupportedFormat)
        }

        guard let audioConverter = AVAudioConverter(from: inputFormat, to: Self.targetFormat) else {
            return .failure(.unsupportedFormat)
        }
        audioConverter.sampleRateConverterQuality = AVAudioQuality.high.rawValue

        generation &+= 1
        tapVersion &+= 1
        let currentGeneration = generation
        let currentTapVersion = tapVersion
        activeToken = token
        pinnedDeviceUID = (deviceUID?.isEmpty == false) ? deviceUID : nil
        activeDeviceUID = resolved.uid
        activeDeviceID = targetDeviceID
        activeFormat = LocalMicAudioFormatDescriptor(inputFormat)
        captureStartedAt = Date()
        recoveryAttempts = 0
        isRecovering = false
        engine = newEngine
        audioQueue.sync {
            self.converter = audioConverter
            self.chunker.reset()
        }

        // Pass `format: nil` so AVAudioEngine uses the live bus output format and never raises
        // an ObjC NSException if CoreAudio negotiates format between inspection and installTap.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            self.processCapturedBuffer(
                buffer,
                token: token,
                generation: currentGeneration,
                tapVersion: currentTapVersion
            )
        }

        do {
            newEngine.prepare()
            try newEngine.start()
            isCapturing = true
            installConfigChangeObserver(for: newEngine, generation: currentGeneration)
            IMicLog.write(
                "mac.localmic",
                "started deviceID=\(targetDeviceID) uid=\(resolved.uid ?? "-") rate=\(Int(inputFormat.sampleRate)) ch=\(inputFormat.channelCount)"
            )
            return .success(())
        } catch {
            cleanupEngine()
            activeToken = nil
            IMicLog.write("mac.localmic", "engine start failed error=\(error.localizedDescription)")
            return .failure(.engineStartFailed(error.localizedDescription))
        }
    }

    private func installConfigChangeObserver(for targetEngine: AVAudioEngine, generation currentGeneration: UInt64) {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: targetEngine,
            queue: .main
        ) { [weak self] _ in
            self?.handleConfigurationChange(generation: currentGeneration)
        }
    }

    private func handleConfigurationChange(generation currentGeneration: UInt64) {
        guard isCapturing, generation == currentGeneration, !isRecovering,
              let active = activeToken, let currentEngine = engine else { return }

        let inputs = inputSnapshot(refresh: true)
        let available = inputs.devices
        let defaultID = inputs.defaultID
        let liveFormat = LocalMicAudioFormatDescriptor(currentEngine.inputNode.outputFormat(forBus: 0))
        let elapsed = Date().timeIntervalSince(captureStartedAt)

        let decision = LocalMicConfigChangePolicy.decide(
            pinnedDeviceUID: pinnedDeviceUID,
            activeDeviceUID: activeDeviceUID,
            activeDeviceID: activeDeviceID,
            activeFormat: activeFormat,
            availableDevices: available,
            defaultDeviceID: defaultID,
            engineRunning: currentEngine.isRunning,
            currentFormat: liveFormat.isValid ? liveFormat : nil,
            elapsedSinceStart: elapsed,
            recoveryAttempts: recoveryAttempts
        )

        switch decision {
        case .ignore:
            IMicLog.write(
                "mac.localmic",
                "config change ignored (same device & format) deviceID=\(activeDeviceID) rate=\(Int(liveFormat.sampleRate)) ch=\(liveFormat.channelCount) elapsed=\(String(format: "%.2fs", elapsed))"
            )
        case .recoverInPlace(let targetID, let targetUID):
            recoveryAttempts += 1
            let attempt = recoveryAttempts
            IMicLog.write(
                "mac.localmic",
                "config change recovering in-place attempt=\(attempt) deviceID=\(targetID) uid=\(targetUID) running=\(currentEngine.isRunning) rate=\(Int(liveFormat.sampleRate)) ch=\(liveFormat.channelCount)"
            )
            recoverEngineInPlace(
                token: active,
                generation: currentGeneration,
                targetDeviceID: targetID,
                targetDeviceUID: targetUID,
                allowDelayedRetry: true
            )
        case .abort:
            IMicLog.write(
                "mac.localmic",
                "config change unrecoverable (device unavailable or retries exhausted); aborting attempts=\(recoveryAttempts) available=\(available.count)"
            )
            stop(flushTail: false)
            onCaptureError?(active, .configurationChanged)
        }
    }

    private func recoverEngineInPlace(
        token: VoiceSessionToken,
        generation currentGeneration: UInt64,
        targetDeviceID: AudioDeviceID,
        targetDeviceUID: String,
        allowDelayedRetry: Bool
    ) {
        guard isCapturing, generation == currentGeneration else { return }
        isRecovering = true
        pendingRecoveryWork?.cancel()
        pendingRecoveryWork = nil

        let needsNewEngine = (engine == nil) || (targetDeviceID != activeDeviceID)
        let activeEngine: AVAudioEngine
        if needsNewEngine {
            cleanupEngine()
            let freshEngine = AVAudioEngine()
            if let pinned = pinnedDeviceUID, !pinned.isEmpty, let audioUnit = freshEngine.inputNode.audioUnit {
                let currentID = Self.currentInputAudioUnitDeviceID(audioUnit)
                if currentID != targetDeviceID {
                    var mutableID = targetDeviceID
                    _ = AudioUnitSetProperty(
                        audioUnit,
                        kAudioOutputUnitProperty_CurrentDevice,
                        kAudioUnitScope_Global,
                        0,
                        &mutableID,
                        UInt32(MemoryLayout<AudioDeviceID>.size)
                    )
                }
            }
            engine = freshEngine
            activeEngine = freshEngine
        } else {
            activeEngine = engine!
            activeEngine.inputNode.removeTap(onBus: 0)
            if activeEngine.isRunning {
                activeEngine.stop()
            }
        }

        let inputNode = activeEngine.inputNode
        let freshFormat = inputNode.outputFormat(forBus: 0)
        guard freshFormat.sampleRate > 0, freshFormat.channelCount > 0,
              let freshConverter = AVAudioConverter(from: freshFormat, to: Self.targetFormat) else {
            isRecovering = false
            if allowDelayedRetry {
                // Hardware format (e.g. Bluetooth HFP sample rate negotiation) may transiently report 0 Hz;
                // retry once after 120 ms before aborting.
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isCapturing, self.generation == currentGeneration,
                          let stillActive = self.activeToken else { return }
                    self.recoverEngineInPlace(
                        token: stillActive,
                        generation: currentGeneration,
                        targetDeviceID: targetDeviceID,
                        targetDeviceUID: targetDeviceUID,
                        allowDelayedRetry: false
                    )
                }
                pendingRecoveryWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
                return
            }
            IMicLog.write("mac.localmic", "in-place recovery failed: invalid format rate=\(freshFormat.sampleRate) ch=\(freshFormat.channelCount)")
            stop(flushTail: false)
            onCaptureError?(token, .configurationChanged)
            return
        }

        freshConverter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        tapVersion &+= 1
        let currentTapVersion = tapVersion
        audioQueue.sync {
            self.converter = freshConverter
        }
        activeDeviceID = targetDeviceID
        activeDeviceUID = targetDeviceUID
        activeFormat = LocalMicAudioFormatDescriptor(freshFormat)

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            self.processCapturedBuffer(
                buffer,
                token: token,
                generation: currentGeneration,
                tapVersion: currentTapVersion
            )
        }

        do {
            activeEngine.prepare()
            try activeEngine.start()
            installConfigChangeObserver(for: activeEngine, generation: currentGeneration)
            isRecovering = false
            IMicLog.write(
                "mac.localmic",
                "recovered in-place deviceID=\(targetDeviceID) uid=\(targetDeviceUID) rate=\(Int(freshFormat.sampleRate)) ch=\(freshFormat.channelCount)"
            )
        } catch {
            isRecovering = false
            IMicLog.write("mac.localmic", "in-place recovery restart failed error=\(error.localizedDescription)")
            stop(flushTail: false)
            onCaptureError?(token, .configurationChanged)
        }
    }

    func stop(flushTail: Bool) {
        let token = activeToken
        let currentGeneration = generation
        generation &+= 1
        isCapturing = false
        activeToken = nil
        cleanupEngine()

        var tailData: Data?
        audioQueue.sync {
            if flushTail {
                tailData = self.chunker.flush()
            } else {
                self.chunker.reset()
            }
        }
        _ = currentGeneration

        if flushTail, let token, let tailData, !tailData.isEmpty {
            if Thread.isMainThread {
                onPCMFrame?(token, tailData)
            } else {
                DispatchQueue.main.sync {
                    self.onPCMFrame?(token, tailData)
                }
            }
        }
    }

    func forceStop(reason: VoiceSessionRejectionReason) {
        let wasCapturing = isCapturing
        stop(flushTail: false)
        if wasCapturing {
            IMicLog.write("mac.localmic", "force stopped reason=\(reason.code)")
        }
        onForceStopped?(reason)
    }

    private func cleanupEngine() {
        pendingRecoveryWork?.cancel()
        pendingRecoveryWork = nil
        isRecovering = false
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
        }
        engine = nil
        audioQueue.sync {
            self.converter = nil
        }
    }

    private func processCapturedBuffer(
        _ buffer: AVAudioPCMBuffer,
        token: VoiceSessionToken,
        generation: UInt64,
        tapVersion: UInt64
    ) {
        guard buffer.frameLength > 0,
              buffer.format.sampleRate > 0,
              buffer.format.channelCount > 0 else { return }
        audioQueue.async { [weak self] in
            guard let self else { return }
            let liveFormat = buffer.format
            let activeConverter: AVAudioConverter
            if let existing = self.converter,
               existing.inputFormat.sampleRate == liveFormat.sampleRate,
               existing.inputFormat.channelCount == liveFormat.channelCount,
               existing.inputFormat.commonFormat == liveFormat.commonFormat,
               existing.inputFormat.isInterleaved == liveFormat.isInterleaved {
                activeConverter = existing
            } else if let rebuilt = AVAudioConverter(from: liveFormat, to: Self.targetFormat) {
                rebuilt.sampleRateConverterQuality = AVAudioQuality.high.rawValue
                self.converter = rebuilt
                activeConverter = rebuilt
            } else {
                return
            }

            let ratio = Self.targetFormat.sampleRate / liveFormat.sampleRate
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: Self.targetFormat,
                frameCapacity: max(64, capacity)
            ) else {
                return
            }

            var didProvideInput = false
            var conversionError: NSError?
            let status = activeConverter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if didProvideInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvideInput = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard conversionError == nil,
                  status == .haveData || status == .inputRanDry,
                  outputBuffer.frameLength > 0,
                  let channelData = outputBuffer.int16ChannelData else {
                return
            }

            let byteCount = Int(outputBuffer.frameLength) * MemoryLayout<Int16>.size
            let pcmData = Data(bytes: channelData[0], count: byteCount)
            let frames = self.chunker.append(pcmData)
            guard !frames.isEmpty else { return }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCapturing, self.generation == generation, self.tapVersion == tapVersion else { return }
                for frame in frames {
                    guard self.isCapturing, self.generation == generation, self.tapVersion == tapVersion else { break }
                    self.onPCMFrame?(token, frame)
                }
            }
        }
    }

    // MARK: - CoreAudio Hardware Change Notifications

    private func installCoreAudioListeners() {
        guard !devicesListenerInstalled else { return }
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let queue = DispatchQueue.main

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devicesBlock: AudioObjectPropertyListenerBlock = { _, _ in
            NotificationCenter.default.post(name: Self.devicesDidChangeNotification, object: nil)
        }
        let status1 = AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddress, queue, devicesBlock)
        if status1 == noErr {
            devicesListenerBlock = devicesBlock
        }

        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defaultBlock: AudioObjectPropertyListenerBlock = { _, _ in
            NotificationCenter.default.post(name: Self.devicesDidChangeNotification, object: nil)
        }
        let status2 = AudioObjectAddPropertyListenerBlock(systemObject, &defaultAddress, queue, defaultBlock)
        if status2 == noErr {
            defaultDeviceListenerBlock = defaultBlock
        }

        devicesListenerInstalled = (status1 == noErr || status2 == noErr)
    }

    private func removeCoreAudioListeners() {
        guard devicesListenerInstalled else { return }
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let queue = DispatchQueue.main

        if let block = devicesListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, queue, block)
            devicesListenerBlock = nil
        }
        if let block = defaultDeviceListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, queue, block)
            defaultDeviceListenerBlock = nil
        }
        devicesListenerInstalled = false
    }
}
