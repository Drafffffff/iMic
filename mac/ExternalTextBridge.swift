import Darwin
import Foundation

struct ExternalTextRequest: Codable {
    var text: String
    var source: String?
}

struct ExternalTextResponse: Codable {
    var ok: Bool
    var pasted: Bool
    var targetApp: String?
    var original: String
    var final: String
    var polishFallback: Bool
    var error: String?
}

/// 本机同用户（0600）Unix Domain Socket 入口：供 Qwen Note 工作台等本机工具
/// 跳过语音前链路，直接复用 VoxChord 现有的润色、词库、自动输入与文本历史后链路。
final class ExternalTextBridge {
    static var socketURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/iMic", isDirectory: true)
        return dir.appendingPathComponent("external.sock")
    }

    private var listenFD: Int32 = -1
    private var running = false
    private let queue = DispatchQueue(label: "imic.external.text.bridge", qos: .userInitiated)
    private let onRequest: (ExternalTextRequest, @escaping (ExternalTextResponse) -> Void) -> Void

    init(onRequest: @escaping (ExternalTextRequest, @escaping (ExternalTextResponse) -> Void) -> Void) {
        self.onRequest = onRequest
    }

    func start() {
        guard !running else { return }
        let url = Self.socketURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        unlink(url.path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            IMicLog.write("mac.external", "socket create failed errno=\(errno)")
            return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(url.path.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (index, byte) in pathBytes.enumerated() {
                buf[index] = UInt8(bitPattern: byte)
            }
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            IMicLog.write("mac.external", "socket bind failed errno=\(errno)")
            Darwin.close(fd)
            return
        }
        chmod(url.path, 0o600)

        guard Darwin.listen(fd, 8) == 0 else {
            IMicLog.write("mac.external", "socket listen failed errno=\(errno)")
            Darwin.close(fd)
            return
        }

        listenFD = fd
        running = true
        IMicLog.write("mac.external", "listening path=\(url.path)")
        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        running = false
        if listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
        }
        unlink(Self.socketURL.path)
    }

    private func acceptLoop() {
        while running, listenFD >= 0 {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if !running { break }
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ fd: Int32) {
        var nosigpipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 128_000 {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                data.append(buffer, count: n)
                if data.contains(0x0A) { break }
            } else {
                break
            }
        }

        let finish: (ExternalTextResponse) -> Void = { response in
            if var encoded = try? JSONEncoder().encode(response) {
                encoded.append(0x0A)
                _ = encoded.withUnsafeBytes { raw in
                    Darwin.write(fd, raw.baseAddress, raw.count)
                }
            }
            Darwin.close(fd)
        }

        guard let request = try? JSONDecoder().decode(ExternalTextRequest.self, from: data) else {
            finish(ExternalTextResponse(
                ok: false, pasted: false, targetApp: nil,
                original: "", final: "", polishFallback: false, error: "invalid_request"
            ))
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else {
                finish(ExternalTextResponse(
                    ok: false, pasted: false, targetApp: nil,
                    original: request.text, final: "", polishFallback: false, error: "unavailable"
                ))
                return
            }
            self.onRequest(request, finish)
        }
    }
}
