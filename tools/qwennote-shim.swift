import Darwin
import Foundation

private struct ExternalRequest: Encodable {
    let text: String
    let source: String
}

private func extractQuery(from args: [String]) -> String {
    var i = 1
    while i < args.count {
        let arg = args[i]
        if (arg == "-p" || arg == "--print"), i + 1 < args.count {
            return args[i + 1]
        }
        if arg.hasPrefix("-p=") {
            return String(arg.dropFirst(3))
        }
        if arg.hasPrefix("--print=") {
            return String(arg.dropFirst(8))
        }
        i += 1
    }

    var positional: [String] = []
    i = 1
    while i < args.count {
        let arg = args[i]
        if arg == "--append-system-prompt" || arg == "--model" || arg == "--output-format" || arg == "--allowedTools" {
            i += 2
            continue
        }
        if !arg.hasPrefix("-") {
            positional.append(arg)
        }
        i += 1
    }
    if !positional.isEmpty {
        return positional.joined(separator: " ")
    }

    if isatty(STDIN_FILENO) == 0 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
    }
    return ""
}

private func sendToVoxChord(text: String) {
    let socketPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/iMic/external.sock")
        .path

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    defer { Darwin.close(fd) }

    var nosigpipe: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))

    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8CString)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count <= maxLen else { return }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (idx, byte) in pathBytes.enumerated() {
            buf[idx] = UInt8(bitPattern: byte)
        }
    }

    let connectRes = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connectRes == 0 else { return }

    guard var payload = try? JSONEncoder().encode(ExternalRequest(text: text, source: "qwennote")) else {
        return
    }
    payload.append(0x0A)
    payload.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var sent = 0
        while sent < raw.count {
            let n = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
            if n <= 0 { break }
            sent += n
        }
    }
    Darwin.shutdown(fd, SHUT_WR)
}

let query = extractQuery(from: CommandLine.arguments).trimmingCharacters(in: .whitespacesAndNewlines)
if !query.isEmpty {
    sendToVoxChord(text: query)
}

// Return an empty sentinel block so qwnotecli completes silently without a spoken receipt.
print("<<<ANSWER>>>")
print("")
print("<<<END>>>")
fflush(stdout)
