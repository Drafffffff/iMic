import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Accumulates 16kHz Mono PCM16 bytes and slices them into exact fixed-size frames
/// (default: 320 samples = 640 bytes = 20ms, matching `IMicLink.frameSamples`).
struct PCMFrameChunker {
    let frameBytes: Int
    private var buffer = Data()

    init(frameSamples: Int = IMicLink.frameSamples) {
        precondition(frameSamples > 0)
        self.frameBytes = frameSamples * 2
    }

    var bufferedByteCount: Int { buffer.count }

    mutating func append(_ pcm: Data) -> [Data] {
        guard !pcm.isEmpty else { return [] }
        buffer.append(pcm)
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

    static func availableInputDevices() -> [MacAudioInputDevice] {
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

        let defaultID = defaultInputDeviceID()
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
        if let uid, !uid.isEmpty,
           let matched = availableInputDevices().first(where: { $0.id == uid }) {
            return matched.deviceID
        }
        return defaultInputDeviceID()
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
        switch Self.permissionStatus() {
        case .authorized:
            break
        case .notDetermined:
            Self.requestPermission { _ in }
            return .failure(.permissionPending)
        case .denied, .restricted:
            return .failure(.permissionDenied)
        }

        if isCapturing {
            stop(flushTail: false)
        }

        guard let targetDeviceID = Self.resolveInputDeviceID(forUID: deviceUID) else {
            return .failure(.noInputDevice)
        }

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode

        // Apply selected CoreAudio input device before inspecting hardware format or installing tap.
        if let audioUnit = inputNode.audioUnit {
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

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            return .failure(.unsupportedFormat)
        }

        guard let audioConverter = AVAudioConverter(from: inputFormat, to: Self.targetFormat) else {
            return .failure(.unsupportedFormat)
        }
        audioConverter.sampleRateConverterQuality = AVAudioQuality.high.rawValue

        generation &+= 1
        let currentGeneration = generation
        activeToken = token
        engine = newEngine
        converter = audioConverter
        audioQueue.sync {
            self.chunker.reset()
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.processCapturedBuffer(
                buffer,
                inputFormat: inputFormat,
                converter: audioConverter,
                token: token,
                generation: currentGeneration
            )
        }

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isCapturing, self.generation == currentGeneration,
                  let active = self.activeToken else { return }
            IMicLog.write("mac.localmic", "configuration changed mid-capture; aborting")
            self.stop(flushTail: false)
            self.onCaptureError?(active, .configurationChanged)
        }

        do {
            newEngine.prepare()
            try newEngine.start()
            isCapturing = true
            IMicLog.write(
                "mac.localmic",
                "started deviceID=\(targetDeviceID) rate=\(Int(inputFormat.sampleRate)) ch=\(inputFormat.channelCount)"
            )
            return .success(())
        } catch {
            cleanupEngine()
            activeToken = nil
            IMicLog.write("mac.localmic", "engine start failed error=\(error.localizedDescription)")
            return .failure(.engineStartFailed(error.localizedDescription))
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
        converter = nil
    }

    private func processCapturedBuffer(
        _ buffer: AVAudioPCMBuffer,
        inputFormat: AVAudioFormat,
        converter: AVAudioConverter,
        token: VoiceSessionToken,
        generation: UInt64
    ) {
        guard buffer.frameLength > 0 else { return }
        audioQueue.async { [weak self] in
            guard let self else { return }
            let ratio = Self.targetFormat.sampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: Self.targetFormat,
                frameCapacity: max(64, capacity)
            ) else {
                return
            }

            var didProvideInput = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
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
                guard let self, self.isCapturing, self.generation == generation else { return }
                for frame in frames {
                    guard self.isCapturing, self.generation == generation else { break }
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
