import AppKit
import ApplicationServices
import Speech

/// Includes the two preferences that affect the permission row even when TCC is unchanged.
struct InputPermissionPresentation: Equatable {
    let state: InputPermissionState
    let keyMissing: Bool
    let automatic: Bool
    let screenCapture: Bool
}

struct InputPermissionState: Equatable {
    let accessibility:Bool
    let posting:Bool
    var allowed:Bool {accessibility && posting}
    var message:String {
        if allowed{return L10n.text("Allowed · Automatic typing available")}
        if accessibility{return L10n.text("Accessibility enabled · Typing permission has not taken effect")}
        return L10n.text("Not authorized · Add the app, then enable its switch")
    }
}

/// Presentation and safe next action for the optional Mac on-device preview permission.
enum LocalSpeechPreviewPermission: Equatable {
    enum Action: Equatable { case request, openSettings, none }
    case ready, notDetermined, denied, restricted, unknown

    init(status: SFSpeechRecognizerAuthorizationStatus) {
        switch status {
        case .authorized: self = .ready
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .restricted: self = .restricted
        @unknown default: self = .unknown
        }
    }

    static func current() -> Self { Self(status: SFSpeechRecognizer.authorizationStatus()) }

    var isReady: Bool { self == .ready }
    var statusMark: String { isReady ? "●" : "○" }
    var action: Action {
        switch self {
        case .notDetermined: return .request
        case .denied, .restricted: return .openSettings
        case .ready, .unknown: return .none
        }
    }
    var detail: String {
        switch self {
        case .ready:
            return L10n.text("Apple Speech previews locally on this Mac while you speak.")
        case .notDetermined:
            return L10n.text("Allow Speech Recognition to preview locally on this Mac while you speak.")
        case .denied:
            return L10n.text("Speech Recognition is off. Allow it in System Settings to preview locally.")
        case .restricted:
            return L10n.text("Speech Recognition is restricted on this Mac. Live preview uses cloud results.")
        case .unknown:
            return L10n.text("Speech Recognition status is unavailable.")
        }
    }
    var buttonTitle: String {
        switch self {
        case .ready: return L10n.text("Ready")
        case .notDetermined: return L10n.text("Enable Local Preview")
        case .denied, .restricted: return L10n.text("Open Settings…")
        case .unknown: return L10n.text("Unavailable")
        }
    }
    var buttonEnabled: Bool { action != .none }
}

enum PermissionApplication {
    static func resolve(running:URL?,bundle:URL)->URL? {
        for candidate in [running,bundle].compactMap({$0}) where candidate.isFileURL && candidate.pathExtension.lowercased()=="app" {
            return candidate.standardizedFileURL
        }
        return nil
    }
    static var current:URL? {resolve(running:NSRunningApplication.current.bundleURL,bundle:Bundle.main.bundleURL)}
}
