import Foundation
import CryptoKit

/// iMic Link 1.0 — Bonjour 发现之上的加密帧协议。
///
/// 设计目标：
/// - 控件与音频共用一条 TCP 流，20ms 音频帧天然有序，不需要重传窗口。
/// - 先用 Curve25519 交换临时密钥，再用六位配对码派生密钥完成首次信任。
/// - 配对成功后双方保存 32 字节令牌，后续会话密钥 = HKDF(ECDH, salt: 令牌)。
/// - 每一帧用 AES-GCM 独立封装（随机 nonce），篡改会被拒绝。
///   会话密钥每次连接重新派生，旧连接的帧无法在新连接中通过校验；但同一连接内
///   没有帧序号，也不区分方向，不能防止路径上的攻击者重放、丢弃、重排或反射已有帧。
public enum IMicLink {
    public static let version = 1
    public static let serviceType = "_imic._tcp"
    public static let maxPayload = 128 * 1024
    /// 预留 JSON 包装与 AES-GCM 开销，防止拼接后的重发文本触发 128 KiB 帧上限断链。
    public static let maxDeliverTextBytes = 96 * 1024
    public static let sampleRate = 16_000
    /// 20ms @ 16kHz mono PCM16.
    public static let frameSamples = 320
    public static let maxSessionSeconds = 600
    /// 少于该时长的误触不送去识别。
    public static let minimumSamples = 8_000
    public static let handshakeTimeout: TimeInterval = 12
    public static let pairingCodeLifetime: TimeInterval = 600
    public static let polishPreferencesFeature = 1 << 4
    public static let gestureControlFeature = 1 << 5
    /// 旧版润色输出（翻译 / 终端命令）的能力位；新版同时声明 polishModesFeature。
    /// 未声明新能力的旧手机保存只修改开关，Mac 保留当前模式、语气和语言。
    public static let polishOutputFeature = 1 << 6
    /// 五种转换模式、四种语气与四种输出语言；不再使用强度和旧场景。
    public static let polishModesFeature = 1 << 7
    /// 支持将手机弦上因焦点丢失保留的完整文字重新填入 Mac（含可选填入并发送）。
    public static let resendTextFeature = 1 << 8
    /// 支持 IMA-ADPCM 4:1 压缩音频帧（LinkFrameKind.sealedAudioADPCM = 4），将 16 kHz 上行带宽从 34 KB/s 降至约 10.3 KB/s。
    public static let audioADPCMFeature = 1 << 9
    public static let bleServiceUUID = "7E570000-7F4A-4C7E-9A2B-1C0D5E6F7A80"
    public static let bleUplinkUUID = "7E570001-7F4A-4C7E-9A2B-1C0D5E6F7A80"
    public static let bleDownlinkUUID = "7E570002-7F4A-4C7E-9A2B-1C0D5E6F7A80"
    /// 只用于发现时筛选目标；信任仍由后续密钥握手建立。
    public static let bleIdentityUUID = "7E570003-7F4A-4C7E-9A2B-1C0D5E6F7A80"
    /// BLE 扫描响应 LocalName 前缀，后接 Mac UUID 的前 8 位大写十六进制指纹（4 字节）。
    public static let bleNamePrefix = "VoxChord:"

    public static func bleShortTag(macID: String) -> String {
        let hex = macID.uppercased().filter { ($0 >= "0" && $0 <= "9") || ($0 >= "A" && $0 <= "F") }
        return String(hex.prefix(8))
    }

    public static func bleLocalName(macID: String) -> String {
        let tag = bleShortTag(macID: macID)
        return tag.count == 8 ? "\(bleNamePrefix)\(tag)" : "VoxChord · BLE"
    }

    public static func isValidAudioEnd(samples: Int, frames: Int) -> Bool {
        guard samples > 0, samples <= sampleRate * maxSessionSeconds, frames > 0 else { return false }
        return frames == (samples + frameSamples - 1) / frameSamples
    }
}

public enum LinkFrameKind: UInt8 {
    case json = 1
    case sealedJSON = 2
    case sealedAudio = 3
    case sealedAudioADPCM = 4
}

public struct LinkFrame: Equatable {
    public let kind: LinkFrameKind
    public let payload: Data
    public init(kind: LinkFrameKind, payload: Data) {
        self.kind = kind
        self.payload = payload
    }
}

public enum LinkError: Error, Equatable, CustomStringConvertible {
    case invalidFrameLength(Int)
    case unknownFrameKind(UInt8)
    case truncatedAudio
    case invalidAudio
    case invalidPublicKey
    case invalidToken
    case invalidPairingCode
    case decryptionFailed
    case encodingFailed
    case decodingFailed

    public var description: String {
        switch self {
        case .invalidFrameLength: return L10n.text("Invalid link frame length")
        case .unknownFrameKind: return L10n.text("Unknown link frame type")
        case .truncatedAudio: return L10n.text("Incomplete audio frame")
        case .invalidAudio: return L10n.text("Invalid audio frame format")
        case .invalidPublicKey: return L10n.text("Invalid link public key")
        case .invalidToken: return L10n.text("Invalid device token")
        case .invalidPairingCode: return L10n.text("Invalid pairing code")
        case .decryptionFailed: return L10n.text("Link verification failed")
        case .encodingFailed: return L10n.text("Link encoding failed")
        case .decodingFailed: return L10n.text("Invalid link message")
        }
    }
}

/// 大端 u32 长度 + u8 类型。长度只描述负载，不含 5 字节头。
public enum LinkWire {
    public static func encode(_ frame: LinkFrame) -> Data {
        var data = Data(capacity: frame.payload.count + 5)
        let length = UInt32(frame.payload.count)
        data.append(UInt8((length >> 24) & 0xff))
        data.append(UInt8((length >> 16) & 0xff))
        data.append(UInt8((length >> 8) & 0xff))
        data.append(UInt8(length & 0xff))
        data.append(frame.kind.rawValue)
        data.append(frame.payload)
        return data
    }

    public static func encode(kind: LinkFrameKind, payload: Data) -> Data {
        encode(LinkFrame(kind: kind, payload: payload))
    }
}

public struct LinkFrameDecoder {
    private var buffer: [UInt8] = []
    public init() {}

    /// 增量解析。保留不完整尾帧，下一次 append 继续。
    public mutating func append(_ data: Data) throws -> [LinkFrame] {
        buffer.append(contentsOf: data)
        var frames: [LinkFrame] = []
        var offset = 0
        while buffer.count - offset >= 5 {
            let length = Int(buffer[offset]) << 24
                | Int(buffer[offset + 1]) << 16
                | Int(buffer[offset + 2]) << 8
                | Int(buffer[offset + 3])
            guard length > 0, length <= IMicLink.maxPayload else {
                throw LinkError.invalidFrameLength(length)
            }
            guard buffer.count - offset - 5 >= length else { break }
            let rawKind = buffer[offset + 4]
            guard let kind = LinkFrameKind(rawValue: rawKind) else {
                throw LinkError.unknownFrameKind(rawKind)
            }
            let start = offset + 5
            frames.append(LinkFrame(kind: kind, payload: Data(buffer[start..<(start + length)])))
            offset = start + length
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

    public mutating func reset() { buffer.removeAll(keepingCapacity: true) }
}

public struct AudioPacket: Equatable {
    public let session: UInt16
    public let seq: UInt32
    public let pcm: Data

    public init(session: UInt16, seq: UInt32, pcm: Data) {
        self.session = session
        self.seq = seq
        self.pcm = pcm
    }

    public func encoded() -> Data {
        var data = Data(capacity: pcm.count + 8)
        data.append(UInt8(session & 0xff))
        data.append(UInt8((session >> 8) & 0xff))
        data.append(UInt8((seq >> 24) & 0xff))
        data.append(UInt8((seq >> 16) & 0xff))
        data.append(UInt8((seq >> 8) & 0xff))
        data.append(UInt8(seq & 0xff))
        let samples = UInt16(pcm.count / 2)
        data.append(UInt8(samples & 0xff))
        data.append(UInt8((samples >> 8) & 0xff))
        data.append(pcm)
        return data
    }

    public static func decode(_ data: Data) throws -> AudioPacket {
        guard data.count >= 8 else { throw LinkError.truncatedAudio }
        let bytes = [UInt8](data)
        let session = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
        let seq = UInt32(bytes[2]) << 24 | UInt32(bytes[3]) << 16 | UInt32(bytes[4]) << 8 | UInt32(bytes[5])
        let samples = Int(UInt16(bytes[6]) | UInt16(bytes[7]) << 8)
        let pcm = Data(bytes[8...])
        guard pcm.count == samples * 2, !pcm.isEmpty else { throw LinkError.invalidAudio }
        return AudioPacket(session: session, seq: seq, pcm: pcm)
    }

    public func encodedADPCM(initialStepIndex: inout Int) throws -> Data {
        guard pcm.count >= 2, pcm.count % 2 == 0 else { throw LinkError.invalidAudio }
        let sampleCount = pcm.count / 2
        guard sampleCount <= Int(UInt16.max) else { throw LinkError.invalidAudio }
        let adpcm = IMAADPCM.encode(pcm: pcm, stepIndex: &initialStepIndex)
        var data = Data(capacity: 8 + adpcm.count)
        data.append(UInt8(session & 0xff))
        data.append(UInt8((session >> 8) & 0xff))
        data.append(UInt8((seq >> 24) & 0xff))
        data.append(UInt8((seq >> 16) & 0xff))
        data.append(UInt8((seq >> 8) & 0xff))
        data.append(UInt8(seq & 0xff))
        let samples = UInt16(sampleCount)
        data.append(UInt8(samples & 0xff))
        data.append(UInt8((samples >> 8) & 0xff))
        data.append(adpcm)
        return data
    }

    public static func decodeADPCM(_ data: Data) throws -> AudioPacket {
        guard data.count >= 12 else { throw LinkError.truncatedAudio }
        let bytes = [UInt8](data)
        let session = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
        let seq = UInt32(bytes[2]) << 24 | UInt32(bytes[3]) << 16 | UInt32(bytes[4]) << 8 | UInt32(bytes[5])
        let samples = Int(UInt16(bytes[6]) | UInt16(bytes[7]) << 8)
        guard samples > 0, samples <= IMicLink.frameSamples * 2 else { throw LinkError.invalidAudio }
        let expectedNibbleBytes = samples / 2
        guard bytes.count == 12 + expectedNibbleBytes else { throw LinkError.invalidAudio }
        let stepIndex = Int(bytes[10])
        guard stepIndex <= 88, bytes[11] == 0 else { throw LinkError.invalidAudio }
        let predictor = Int16(bitPattern: UInt16(bytes[8]) | (UInt16(bytes[9]) << 8))
        let pcm = IMAADPCM.decode(
            predictor: predictor,
            initialStepIndex: stepIndex,
            nibbles: bytes[12...],
            sampleCount: samples
        )
        return AudioPacket(session: session, seq: seq, pcm: pcm)
    }
}

/// Standard DVI/IMA 4-bit ADPCM codec for 16 kHz mono signed-16-bit PCM.
/// Each block carries its own initial predictor (sample 0) and step index so
/// frames remain independently decodable across audio.need replays.
public enum IMAADPCM {
    public static let stepTable: [Int32] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]

    public static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8
    ]

    public static func encode(pcm: Data, stepIndex: inout Int) -> Data {
        let count = pcm.count / 2
        guard count > 0 else { return Data() }
        var index = min(max(stepIndex, 0), 88)
        let nibbleBytes = count / 2
        var out = Data(capacity: 4 + nibbleBytes)

        let first: Int16 = pcm.withUnsafeBytes { raw in
            Int16(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: Int16.self))
        }
        let firstBits = UInt16(bitPattern: first)
        out.append(UInt8(firstBits & 0xff))
        out.append(UInt8((firstBits >> 8) & 0xff))
        out.append(UInt8(index))
        out.append(0)

        var predictor = Int32(first)
        var currentByte: UInt8 = 0
        var highNibble = false

        pcm.withUnsafeBytes { raw in
            for i in 1..<count {
                let sample = Int32(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)))
                var diff = sample - predictor
                var code: UInt8 = 0
                if diff < 0 {
                    code = 8
                    diff = -diff
                }
                var step = stepTable[index]
                var vpdiff = step >> 3
                if diff >= step {
                    code |= 4
                    diff -= step
                    vpdiff += step
                }
                step >>= 1
                if diff >= step {
                    code |= 2
                    diff -= step
                    vpdiff += step
                }
                step >>= 1
                if diff >= step {
                    code |= 1
                    vpdiff += step
                }
                predictor += (code & 8) != 0 ? -vpdiff : vpdiff
                if predictor > 32767 { predictor = 32767 }
                else if predictor < -32768 { predictor = -32768 }
                index += indexTable[Int(code)]
                if index < 0 { index = 0 }
                else if index > 88 { index = 88 }

                if highNibble {
                    currentByte |= (code << 4)
                    out.append(currentByte)
                    currentByte = 0
                    highNibble = false
                } else {
                    currentByte = code & 0x0f
                    highNibble = true
                }
            }
        }
        if highNibble {
            out.append(currentByte)
        }
        stepIndex = index
        return out
    }

    public static func decode(
        predictor initialPredictor: Int16,
        initialStepIndex: Int,
        nibbles: ArraySlice<UInt8>,
        sampleCount: Int
    ) -> Data {
        var out = Data(capacity: sampleCount * 2)
        func appendSample(_ s: Int16) {
            let bits = UInt16(bitPattern: s)
            out.append(UInt8(bits & 0xff))
            out.append(UInt8((bits >> 8) & 0xff))
        }
        appendSample(initialPredictor)
        guard sampleCount > 1 else { return out }

        var predictor = Int32(initialPredictor)
        var index = min(max(initialStepIndex, 0), 88)
        var produced = 1

        for byte in nibbles {
            let lo = byte & 0x0f
            predictor = stepDecode(nibble: lo, predictor: predictor, index: &index)
            appendSample(Int16(predictor))
            produced += 1
            if produced >= sampleCount { break }

            let hi = (byte >> 4) & 0x0f
            predictor = stepDecode(nibble: hi, predictor: predictor, index: &index)
            appendSample(Int16(predictor))
            produced += 1
            if produced >= sampleCount { break }
        }
        return out
    }

    @inline(__always)
    private static func stepDecode(nibble code: UInt8, predictor: Int32, index: inout Int) -> Int32 {
        let step = stepTable[index]
        var vpdiff = step >> 3
        if (code & 4) != 0 { vpdiff += step }
        if (code & 2) != 0 { vpdiff += step >> 1 }
        if (code & 1) != 0 { vpdiff += step >> 2 }
        var next = predictor + ((code & 8) != 0 ? -vpdiff : vpdiff)
        if next > 32767 { next = 32767 }
        else if next < -32768 { next = -32768 }
        index += indexTable[Int(code)]
        if index < 0 { index = 0 }
        else if index > 88 { index = 88 }
        return next
    }
}

public struct LinkPolishPreferences: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var options: PolishOptions

    public init(enabled: Bool, options: PolishOptions) {
        self.enabled = enabled
        self.options = options
    }

    /// 旧手机只允许修改开关，避免把不理解的新模式、语气和语言覆盖为默认值。
    public func applying(_ request: LinkPolishPreferences, features: Int) -> LinkPolishPreferences {
        features & IMicLink.polishModesFeature != 0
            ? request : LinkPolishPreferences(enabled: request.enabled, options: options)
    }
}

public struct DeviceTelemetry: Equatable, Sendable {
    public var deviceType: String?
    public var hwRev: String?
    public var fwVersion: String?
    public var batteryMV: Int?
    public var batteryPct: Int?
    public var usbPowered: Bool?
    public var chargingState: String?
    public var hostSlot: Int?
    public var pairedSlots: Int?

    public init(
        deviceType: String? = nil,
        hwRev: String? = nil,
        fwVersion: String? = nil,
        batteryMV: Int? = nil,
        batteryPct: Int? = nil,
        usbPowered: Bool? = nil,
        chargingState: String? = nil,
        hostSlot: Int? = nil,
        pairedSlots: Int? = nil
    ) {
        self.deviceType = deviceType
        self.hwRev = hwRev
        self.fwVersion = fwVersion
        self.batteryMV = batteryMV
        self.batteryPct = batteryPct
        self.usbPowered = usbPowered
        self.chargingState = chargingState
        self.hostSlot = hostSlot
        self.pairedSlots = pairedSlots
    }

    public mutating func merge(from message: LinkMessage) {
        if let v = message.deviceType { deviceType = v }
        if let v = message.hwRev { hwRev = v }
        if let v = message.fwVersion { fwVersion = v }
        if let v = message.batteryMV { batteryMV = v }
        if let v = message.batteryPct { batteryPct = v }
        if let v = message.usbPowered { usbPowered = v }
        if let v = message.chargingState { chargingState = v }
        if let v = message.hostSlot { hostSlot = v }
        if let v = message.pairedSlots { pairedSlots = v }
    }
}

public struct LinkMessage: Codable, Equatable {
    public var t: String
    public var v: Int?
    public var deviceID: String?
    public var deviceName: String?
    public var deviceType: String?
    public var hwRev: String?
    public var fwVersion: String?
    public var batteryMV: Int?
    public var batteryPct: Int?
    public var usbPowered: Bool?
    public var chargingState: String?
    public var hostSlot: Int?
    public var pairedSlots: Int?
    public var publicKey: String?
    public var hasToken: Bool?
    public var macID: String?
    public var name: String?
    public var status: String?
    public var token: String?
    public var session: Int?
    public var seq: Int?
    public var samples: Int?
    public var frames: Int?
    public var text: String?
    public var latency: Double?
    public var pasted: Bool?
    public var copied: Bool?
    public var target: String?
    public var code: String?
    public var message: String?
    public var phase: String?
    public var action: String?
    public var features: Int?
    public var polish: LinkPolishPreferences?
    public var ts: Double?

    public init(t: String) { self.t = t }

    enum CodingKeys: String, CodingKey {
        case t, v
        case deviceID = "device_id"
        case deviceName = "device_name"
        case deviceType = "device_type"
        case hwRev = "hw_rev"
        case fwVersion = "fw_version"
        case batteryMV = "battery_mv"
        case batteryPct = "battery_pct"
        case usbPowered = "usb_powered"
        case chargingState = "charging_state"
        case hostSlot = "host_slot"
        case pairedSlots = "paired_slots"
        case publicKey = "public_key"
        case hasToken = "has_token"
        case macID = "mac_id"
        case name, status, token, session, seq, samples, frames, text, latency, pasted, copied, target, code, message, phase, action, features, polish, ts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        t = try container.decode(String.self, forKey: .t)
        v = try container.decodeIfPresent(Int.self, forKey: .v)
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName)
        deviceType = try container.decodeIfPresent(String.self, forKey: .deviceType)
        hwRev = try container.decodeIfPresent(String.self, forKey: .hwRev)
        fwVersion = try container.decodeIfPresent(String.self, forKey: .fwVersion)
        batteryMV = try container.decodeIfPresent(Int.self, forKey: .batteryMV)
        batteryPct = try container.decodeIfPresent(Int.self, forKey: .batteryPct)
        usbPowered = try container.decodeIfPresent(Bool.self, forKey: .usbPowered)
        chargingState = try container.decodeIfPresent(String.self, forKey: .chargingState)
        hostSlot = try container.decodeIfPresent(Int.self, forKey: .hostSlot)
        pairedSlots = try container.decodeIfPresent(Int.self, forKey: .pairedSlots)
        publicKey = try container.decodeIfPresent(String.self, forKey: .publicKey)
        hasToken = try container.decodeIfPresent(Bool.self, forKey: .hasToken)
        macID = try container.decodeIfPresent(String.self, forKey: .macID)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        token = try container.decodeIfPresent(String.self, forKey: .token)
        session = try container.decodeIfPresent(Int.self, forKey: .session)
        seq = try container.decodeIfPresent(Int.self, forKey: .seq)
        samples = try container.decodeIfPresent(Int.self, forKey: .samples)
        frames = try container.decodeIfPresent(Int.self, forKey: .frames)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        latency = try container.decodeIfPresent(Double.self, forKey: .latency)
        pasted = try container.decodeIfPresent(Bool.self, forKey: .pasted)
        copied = try container.decodeIfPresent(Bool.self, forKey: .copied)
        target = try container.decodeIfPresent(String.self, forKey: .target)
        code = try container.decodeIfPresent(String.self, forKey: .code)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        phase = try container.decodeIfPresent(String.self, forKey: .phase)
        action = try container.decodeIfPresent(String.self, forKey: .action)
        features = try container.decodeIfPresent(Int.self, forKey: .features)
        polish = try container.decodeIfPresent(LinkPolishPreferences.self, forKey: .polish)
        ts = try container.decodeIfPresent(Double.self, forKey: .ts)

        if t == "input.state" {
            guard let seq, seq >= 0, status == "ready" || status == "busy" else { throw LinkError.decodingFailed }
        }
        if t == "input", action == "clear" {
            guard let seq, seq >= 0 else { throw LinkError.decodingFailed }
        }
        if t == "input.result" {
            guard (action == "clear" || action == "return"), let seq, seq >= 0, status == "applied" || status == "rejected" else {
                throw LinkError.decodingFailed
            }
        }
        if t == "text.deliver" {
            guard let seq, seq >= 0,
                  let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  action == nil || action == "type" || action == "type_and_return" else {
                throw LinkError.decodingFailed
            }
        }
        if t == "text.delivered" {
            guard let seq, seq >= 0,
                  status == "applied" || status == "rejected",
                  pasted != nil,
                  action == nil || action == "type" || action == "type_and_return" else {
                throw LinkError.decodingFailed
            }
        }

        if t == "polish.settings" || t == "polish.saved"
            || (t == "settings" && (features ?? 0) & IMicLink.polishPreferencesFeature != 0) {
            guard polish != nil else {
                throw DecodingError.keyNotFound(
                    CodingKeys.polish,
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "润色偏好必须完整提供")
                )
            }
        }
        if ["settings", "polish.settings", "polish.saved"].contains(t),
           (features ?? 0) & IMicLink.polishModesFeature != 0 {
            enum PresetKeys: String, CodingKey { case options, mode, tone, output }
            let preferences = try container.nestedContainer(keyedBy: PresetKeys.self, forKey: .polish)
            let options = try preferences.nestedContainer(keyedBy: PresetKeys.self, forKey: .options)
            _ = try options.decode(PolishMode.self, forKey: .mode)
            _ = try options.decode(PolishTone.self, forKey: .tone)
            let output = try options.decode(PolishOutput.self, forKey: .output)
            guard PolishOutput.languages.contains(output) else { throw LinkError.decodingFailed }
        }
        if t == "polish.saved", (features ?? 0) & IMicLink.polishPreferencesFeature == 0 {
            throw DecodingError.dataCorruptedError(
                forKey: .features, in: container, debugDescription: "保存确认必须声明润色偏好能力"
            )
        }
    }

    public static func hello(
        deviceID: String,
        deviceName: String,
        publicKey: String,
        hasToken: Bool,
        deviceType: String? = nil,
        telemetry: DeviceTelemetry? = nil
    ) -> LinkMessage {
        var m = LinkMessage(t: "hello")
        m.v = IMicLink.version
        m.deviceID = deviceID
        m.deviceName = deviceName
        m.deviceType = deviceType ?? telemetry?.deviceType
        m.hwRev = telemetry?.hwRev
        m.fwVersion = telemetry?.fwVersion
        m.batteryMV = telemetry?.batteryMV
        m.batteryPct = telemetry?.batteryPct
        m.usbPowered = telemetry?.usbPowered
        m.chargingState = telemetry?.chargingState
        m.hostSlot = telemetry?.hostSlot
        m.pairedSlots = telemetry?.pairedSlots
        m.publicKey = publicKey
        m.hasToken = hasToken
        return m
    }

    public static func helloReply(macID: String, name: String, publicKey: String, status: String) -> LinkMessage {
        var m = LinkMessage(t: "hello")
        m.v = IMicLink.version
        m.macID = macID
        m.name = name
        m.publicKey = publicKey
        m.status = status
        return m
    }

    public static func pair(deviceID: String, deviceName: String, token: String) -> LinkMessage {
        var m = LinkMessage(t: "pair")
        m.deviceID = deviceID
        m.deviceName = deviceName
        m.token = token
        return m
    }

    public static func paired(macID: String, name: String) -> LinkMessage {
        var m = LinkMessage(t: "paired")
        m.macID = macID
        m.name = name
        return m
    }

    public static func auth() -> LinkMessage { LinkMessage(t: "auth") }
    public static func ready() -> LinkMessage { LinkMessage(t: "ready") }

    public static func error(_ code: String, _ message: String) -> LinkMessage {
        var m = LinkMessage(t: "error")
        m.code = code
        m.message = message
        return m
    }

    public static func audioStart(session: Int) -> LinkMessage {
        var m = LinkMessage(t: "audio.start")
        m.session = session
        return m
    }

    public static func audioEnd(session: Int, samples: Int, frames: Int) -> LinkMessage {
        var m = LinkMessage(t: "audio.end")
        m.session = session
        m.samples = samples
        m.frames = frames
        return m
    }

    public static func audioCancel(session: Int) -> LinkMessage {
        var m = LinkMessage(t: "audio.cancel")
        m.session = session
        return m
    }

    /// Mac → iPhone：当前会话从 from 开始缺失，请用本地音频日志补发。
    public static func audioNeed(session: Int, from: Int) -> LinkMessage {
        var m = LinkMessage(t: "audio.need")
        m.session = session
        m.seq = from
        return m
    }

    /// iPhone → Mac：中心弦的手势输入。action 为 return / delete / left / right。
    public static func input(_ action: String, revision: Int? = nil) -> LinkMessage {
        var m = LinkMessage(t: "input")
        m.action = action
        m.seq = revision
        return m
    }

    public static func inputState(revision: Int, ready: Bool) -> LinkMessage {
        var m = LinkMessage(t: "input.state")
        m.seq = revision
        m.status = ready ? "ready" : "busy"
        return m
    }

    public static func inputResult(revision: Int, applied: Bool, action: String = "clear", code: String? = nil, message: String? = nil) -> LinkMessage {
        var m = LinkMessage(t: "input.result")
        m.action = action
        m.seq = revision
        m.status = applied ? "applied" : "rejected"
        m.code = code
        m.message = message
        return m
    }

    /// iPhone → Mac：Apple Speech 的临时转写，用于实时输入预览。
    public static func preview(_ text: String) -> LinkMessage {
        var m = LinkMessage(t: "preview")
        m.text = text
        return m
    }

    /// Mac → iPhone：功能位与当前 Mac 保存的完整润色偏好。
    public static func settings(features: Int, polish: LinkPolishPreferences) -> LinkMessage {
        var m = LinkMessage(t: "settings")
        m.features = features
        m.polish = polish
        return m
    }

    /// iPhone → Mac：请求保存完整润色偏好，仅用于认证后的加密链路。
    /// `features` 声明手机理解的偏好字段（`polishOutputFeature` 与 `polishModesFeature`）。
    public static func polishSettings(_ preferences: LinkPolishPreferences, features: Int? = nil) -> LinkMessage {
        var m = LinkMessage(t: "polish.settings")
        m.polish = preferences
        m.features = features
        return m
    }

    /// Mac → iPhone：本次保存请求的明确确认，不与普通状态广播混淆。
    public static func polishSaved(features: Int, polish: LinkPolishPreferences) -> LinkMessage {
        var m = settings(features: features, polish: polish)
        m.t = "polish.saved"
        return m
    }

    public static func state(session: Int, phase: String) -> LinkMessage {
        var m = LinkMessage(t: "state")
        m.session = session
        m.phase = phase
        return m
    }

    public static func result(
        session: Int,
        text: String,
        latency: Double,
        pasted: Bool,
        target: String?,
        code: String? = nil,
        message: String? = nil,
        copied: Bool? = nil
    ) -> LinkMessage {
        var m = LinkMessage(t: "result")
        m.session = session
        m.text = text
        m.latency = latency
        m.pasted = pasted
        m.copied = copied
        m.target = target
        m.code = code
        m.message = message
        return m
    }

    /// iPhone → Mac：将弦上保留的未写入文字重新填入当前 Mac 输入框。
    /// `action` 为 `"type"`（仅填入）或 `"type_and_return"`（填入成功后立即按回车发送）。
    public static func textDeliver(seq: Int, text: String, action: String = "type") -> LinkMessage {
        var m = LinkMessage(t: "text.deliver")
        m.seq = seq
        m.text = text
        m.action = action
        return m
    }

    /// Mac → iPhone：重发文字的权威结果确认。
    public static func textDelivered(
        seq: Int,
        action: String = "type",
        applied: Bool,
        pasted: Bool,
        target: String? = nil,
        code: String? = nil,
        message: String? = nil,
        copied: Bool? = nil
    ) -> LinkMessage {
        var m = LinkMessage(t: "text.delivered")
        m.seq = seq
        m.action = action
        m.status = applied ? "applied" : "rejected"
        m.pasted = pasted
        m.copied = copied
        m.target = target
        m.code = code
        m.message = message
        return m
    }

    public static func failure(session: Int, code: String, message: String) -> LinkMessage {
        var m = LinkMessage(t: "failure")
        m.session = session
        m.code = code
        m.message = message
        return m
    }

    public static func ping(_ ts: Double) -> LinkMessage {
        var m = LinkMessage(t: "ping")
        m.ts = ts
        return m
    }

    public static func pong(_ ts: Double, telemetry: DeviceTelemetry? = nil) -> LinkMessage {
        var m = LinkMessage(t: "pong")
        m.ts = ts
        m.batteryMV = telemetry?.batteryMV
        m.batteryPct = telemetry?.batteryPct
        m.usbPowered = telemetry?.usbPowered
        m.chargingState = telemetry?.chargingState
        m.hostSlot = telemetry?.hostSlot
        m.pairedSlots = telemetry?.pairedSlots
        return m
    }

    public func encoded() throws -> Data {
        do { return try JSONEncoder().encode(self) }
        catch { throw LinkError.encodingFailed }
    }

    public static func decode(_ data: Data) throws -> LinkMessage {
        do { return try JSONDecoder().decode(LinkMessage.self, from: data) }
        catch { throw LinkError.decodingFailed }
    }
}

public enum LinkCrypto {
    public static let info = Data("iMic-link-v1".utf8)

    public static func makePrivateKey() -> Curve25519.KeyAgreement.PrivateKey {
        Curve25519.KeyAgreement.PrivateKey()
    }

    public static func publicKeyBase64(_ key: Curve25519.KeyAgreement.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64EncodedString()
    }

    public static func parsePublicKey(_ base64: String) throws -> Curve25519.KeyAgreement.PublicKey {
        guard let data = Data(base64Encoded: base64), data.count == 32 else {
            throw LinkError.invalidPublicKey
        }
        do { return try Curve25519.KeyAgreement.PublicKey(rawRepresentation: data) }
        catch { throw LinkError.invalidPublicKey }
    }

    public static func pairingCipher(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKey: String,
        code: String
    ) throws -> LinkCipher {
        guard PairingCode.isValid(code) else { throw LinkError.invalidPairingCode }
        let salt = Data(SHA256.hash(data: Data(("iMic-pair-v1:" + code).utf8)))
        return try cipher(privateKey: privateKey, peerPublicKey: peerPublicKey, salt: salt, info: "iMic-pair-v1")
    }

    public static func sessionCipher(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKey: String,
        token: Data
    ) throws -> LinkCipher {
        guard token.count == 32 else { throw LinkError.invalidToken }
        return try cipher(privateKey: privateKey, peerPublicKey: peerPublicKey, salt: token, info: "iMic-session-v1")
    }

    private static func cipher(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKey: String,
        salt: Data,
        info: String
    ) throws -> LinkCipher {
        let peer = try parsePublicKey(peerPublicKey)
        let shared: SharedSecret
        do { shared = try privateKey.sharedSecretFromKeyAgreement(with: peer) }
        catch { throw LinkError.invalidPublicKey }
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data(info.utf8),
            outputByteCount: 32
        )
        return LinkCipher(key: key)
    }
}

public struct LinkCipher {
    public let key: SymmetricKey

    public func seal(_ plaintext: Data) throws -> Data {
        do {
            let box = try AES.GCM.seal(plaintext, using: key)
            guard let combined = box.combined else { throw LinkError.encodingFailed }
            return combined
        } catch let error as LinkError {
            throw error
        } catch {
            throw LinkError.encodingFailed
        }
    }

    public func open(_ sealed: Data) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw LinkError.decryptionFailed
        }
    }
}

public enum PairingCode {
    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(format: "%06d", Int.random(in: 0...999_999, using: &generator))
    }

    public static func formatted(_ code: String) -> String {
        guard code.count == 6 else { return code }
        let middle = code.index(code.startIndex, offsetBy: 3)
        return "\(code[..<middle]) \(code[middle...])"
    }

    /// 只接受 ASCII 0-9；`Character.isNumber` 也会放行「五」「½」「٣」等字符。
    public static func isValid(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    public static func normalize(_ text: String) -> String {
        String(text.filter { $0.isASCII && $0.isWholeNumber }.prefix(6))
    }
}

/// 配对码在线尝试的全局限速。按 Mac 计数而非按连接计数，重连不能清零。
/// 达到上限后调用方必须轮换配对码；冷却时长逐次翻倍，配对成功或用户在 Mac 上手动换码后复位。
public struct PairingThrottle: Equatable {
    public static let failureLimit = 5
    public static let baseLockout: TimeInterval = 30
    public static let maxLockout: TimeInterval = 15 * 60

    public private(set) var failures = 0
    public private(set) var lockouts = 0
    public private(set) var lockedUntil: Date?

    public init() {}

    /// 冷却剩余秒数；未锁定返回 nil。
    public func remainingLock(at now: Date) -> TimeInterval? {
        guard let lockedUntil, now < lockedUntil else { return nil }
        return lockedUntil.timeIntervalSince(now)
    }

    /// 记一次配对码错误；本次触发冷却时返回 true，调用方须同时轮换配对码。
    public mutating func recordFailure(at now: Date) -> Bool {
        failures += 1
        guard failures >= Self.failureLimit else { return false }
        failures = 0
        let lockout = min(Self.maxLockout, Self.baseLockout * pow(2, Double(lockouts)))
        lockouts += 1
        lockedUntil = now.addingTimeInterval(lockout)
        return true
    }

    /// 配对码自然过期轮换：旧码上的错误次数作废，冷却与升级保持不变。
    public mutating func codeRotated() { failures = 0 }

    public mutating func reset() { self = PairingThrottle() }
}

/// Mac-side bounded idempotency cache for `text.deliver` requests keyed by
/// `(deviceID, seq, action, SHA-256(text))`.
/// Only confirmed `pasted == true` outcomes are cached so retries after timeout or reconnect
/// replay the authoritative confirmation without typing duplicate text, while a reused `seq`
/// after an iPhone app restart or an action/text change never replays stale text.
public struct TextDeliveryCache: Equatable {
    public struct Key: Hashable, Equatable {
        public let deviceID: String
        public let seq: Int
        public let action: String
        public let textHash: String

        public init(deviceID: String, seq: Int, action: String, textHash: String) {
            self.deviceID = deviceID
            self.seq = seq
            self.action = action
            self.textHash = textHash
        }

        public init(deviceID: String, seq: Int, action: String, text: String) {
            self.init(
                deviceID: deviceID,
                seq: seq,
                action: action,
                textHash: TextDeliveryCache.hashText(text)
            )
        }
    }

    public static let defaultCapacity = 32
    private let capacity: Int
    private var order: [Key] = []
    private var entries: [Key: LinkMessage] = [:]

    public init(capacity: Int = defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public static func hashText(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func cachedReply(deviceID: String, seq: Int, action: String, text: String) -> LinkMessage? {
        entries[Key(deviceID: deviceID, seq: seq, action: action, text: text)]
    }

    public mutating func record(deviceID: String, seq: Int, action: String, text: String, reply: LinkMessage) {
        guard reply.t == "text.delivered", reply.pasted == true else { return }
        let key = Key(deviceID: deviceID, seq: seq, action: action, text: text)
        if entries[key] == nil {
            order.append(key)
        }
        entries[key] = reply
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    public mutating func removeAll(forDeviceID deviceID: String) {
        order.removeAll { $0.deviceID == deviceID }
        entries = entries.filter { $0.key.deviceID != deviceID }
    }

    public mutating func reset() {
        order.removeAll(keepingCapacity: true)
        entries.removeAll(keepingCapacity: true)
    }
}
