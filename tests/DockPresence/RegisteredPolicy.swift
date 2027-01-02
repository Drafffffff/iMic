import AppKit

// The CLI test process can keep reporting its launch policy (.prohibited)
// after a successful policy change. Verify the registered app type directly.
func registeredPolicy() -> NSApplication.ActivationPolicy? {
    let task = Process(), output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
    task.arguments = ["info", "-only", "applicationtype", String(getpid())]
    task.standardOutput = output
    do { try task.run() } catch { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { return nil }
    switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
    case #""ApplicationType"="UIElement""#: return .accessory
    case #""ApplicationType"="Foreground""#: return .regular
    default: return nil
    }
}
