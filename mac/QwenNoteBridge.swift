import Foundation

enum QwenNoteBridgeStatus: Equatable {
    case notInstalled
    case inactive
    case active
}

enum QwenNoteBridgeError: LocalizedError {
    case notInstalled
    case missingHelper
    case invalidConfig
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return L10n.text("qwnotecli not found. Install and sign in to qwnotecli first.")
        case .missingHelper:
            return L10n.text("Built-in QwenNote helper is missing from this VoxChord build.")
        case .invalidConfig:
            return L10n.text("Unable to read qwnotecli configuration.")
        case .commandFailed(let detail):
            return detail
        }
    }
}

/// Manages optional local takeover of qwnotecli (QwenNote A2 bridge) so voice
/// messages route straight into VoxChord's polish and typing pipeline.
enum QwenNoteBridge {
    private static let launchAgentLabel = "qwennotecli-bridge"

    private static var homeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    static var configURL: URL {
        homeURL.appendingPathComponent(".qwcli-bridge/config.json")
    }

    static var plistURL: URL {
        homeURL.appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    static var appSupportDir: URL {
        homeURL.appendingPathComponent("Library/Application Support/iMic", isDirectory: true)
    }

    static var shimBinDir: URL {
        appSupportDir.appendingPathComponent("qwennote-bin", isDirectory: true)
    }

    static var shimSymlinkURL: URL {
        shimBinDir.appendingPathComponent("claude")
    }

    static var backupDir: URL {
        appSupportDir.appendingPathComponent("qwennote-backup", isDirectory: true)
    }

    static var helperURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/voxchord-qwennote-shim")
    }

    static var isInstalled: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: configURL.path) && fm.fileExists(atPath: plistURL.path)
    }

    static func status() -> QwenNoteBridgeStatus {
        guard isInstalled else { return .notInstalled }
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let env = plist["EnvironmentVariables"] as? [String: Any],
              let path = env["PATH"] as? String else {
            return .inactive
        }
        let firstEntry = path.split(separator: ":").first.map(String.init)
        guard firstEntry == shimBinDir.path else { return .inactive }
        guard FileManager.default.fileExists(atPath: shimSymlinkURL.path) else { return .inactive }
        if let cfgData = try? Data(contentsOf: configURL),
           let cfg = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any],
           let agent = cfg["defaultAgent"] as? String,
           agent == "claude" {
            return .active
        }
        return .inactive
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try enable()
        } else {
            try disable()
        }
    }

    static func enable() throws {
        let fm = FileManager.default
        guard isInstalled else { throw QwenNoteBridgeError.notInstalled }
        guard fm.isExecutableFile(atPath: helperURL.path) else {
            throw QwenNoteBridgeError.missingHelper
        }

        // 1. Save pristine backup once before first takeover.
        let backupConfig = backupDir.appendingPathComponent("config.json")
        let backupPlist = backupDir.appendingPathComponent("\(launchAgentLabel).plist")
        if !fm.fileExists(atPath: backupConfig.path) || !fm.fileExists(atPath: backupPlist.path) {
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !fm.fileExists(atPath: backupConfig.path) {
                try fm.copyItem(at: configURL, to: backupConfig)
            }
            if !fm.fileExists(atPath: backupPlist.path) {
                try fm.copyItem(at: plistURL, to: backupPlist)
            }
        }

        // 2. Point shimBinDir/claude -> VoxChord.app/Contents/Helpers/voxchord-qwennote-shim
        try fm.createDirectory(at: shimBinDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fm.fileExists(atPath: shimSymlinkURL.path) || (try? fm.attributesOfItem(atPath: shimSymlinkURL.path)) != nil {
            try? fm.removeItem(at: shimSymlinkURL)
        }
        try fm.createSymbolicLink(at: shimSymlinkURL, withDestinationURL: helperURL)

        // 3. Update ~/.qwcli-bridge/config.json: route through claude slot silently without notifications,
        // and report this Mac's localized computer name so multiple Macs are easy to distinguish on A2.
        let cfgData = try Data(contentsOf: configURL)
        guard var cfg = try JSONSerialization.jsonObject(with: cfgData) as? [String: Any] else {
            throw QwenNoteBridgeError.invalidConfig
        }
        let macName = (Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        cfg["defaultAgent"] = "claude"
        cfg["notifyOnTask"] = false
        cfg["openPanelOnTask"] = false
        if !macName.isEmpty {
            cfg["cliAgentNickName"] = macName
            cfg["deviceName"] = macName
        }
        let updatedCfg = try JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted, .sortedKeys])
        try updatedCfg.write(to: configURL, options: .atomic)

        // 4. Prepend shimBinDir to LaunchAgent PATH (isolated to qwnotecli daemon only).
        let plistData = try Data(contentsOf: plistURL)
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard var plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: &format) as? [String: Any] else {
            throw QwenNoteBridgeError.invalidConfig
        }
        var env = (plist["EnvironmentVariables"] as? [String: Any]) ?? [:]
        let oldPath = (env["PATH"] as? String) ?? "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let parts = oldPath.split(separator: ":").map(String.init).filter { !$0.isEmpty && $0 != shimBinDir.path }
        env["PATH"] = ([shimBinDir.path] + parts).joined(separator: ":")
        plist["EnvironmentVariables"] = env
        let updatedPlist = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try updatedPlist.write(to: plistURL, options: .atomic)

        // 5. Reload LaunchAgent so PATH & config take effect immediately.
        reloadLaunchAgent()
        IMicLog.write("mac.qwennote", "enabled helper=\(helperURL.path)")
    }

    static func disable() throws {
        let fm = FileManager.default
        let backupConfig = backupDir.appendingPathComponent("config.json")
        let backupPlist = backupDir.appendingPathComponent("\(launchAgentLabel).plist")

        if fm.fileExists(atPath: backupConfig.path) {
            let data = try Data(contentsOf: backupConfig)
            try data.write(to: configURL, options: .atomic)
        }
        if fm.fileExists(atPath: backupPlist.path) {
            let data = try Data(contentsOf: backupPlist)
            try data.write(to: plistURL, options: .atomic)
        } else if fm.fileExists(atPath: plistURL.path),
                  let plistData = try? Data(contentsOf: plistURL),
                  var plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                  var env = plist["EnvironmentVariables"] as? [String: Any],
                  let oldPath = env["PATH"] as? String {
            let cleaned = oldPath.split(separator: ":").map(String.init).filter { !$0.isEmpty && $0 != shimBinDir.path }
            env["PATH"] = cleaned.joined(separator: ":")
            plist["EnvironmentVariables"] = env
            if let updated = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? updated.write(to: plistURL, options: .atomic)
            }
        }

        try? fm.removeItem(at: shimSymlinkURL)
        if isInstalled {
            reloadLaunchAgent()
        }
        IMicLog.write("mac.qwennote", "disabled and restored")
    }

    private static func reloadLaunchAgent() {
        let domain = "gui/\(getuid())"
        _ = runLaunchctl(["bootout", "\(domain)/\(launchAgentLabel)"])
        let res = runLaunchctl(["bootstrap", domain, plistURL.path])
        if res != 0 {
            _ = runLaunchctl(["kickstart", "-k", "\(domain)/\(launchAgentLabel)"])
        }
    }

    @discardableResult
    private static func runLaunchctl(_ args: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
