import Foundation

// Both schedules are owned and reconciled on the main thread.
final class InputWatchdog {
    private(set) var presentation: InputPermissionPresentation?
    private(set) var timer: Timer?

    @discardableResult
    func update(_ next: InputPermissionPresentation) -> Bool {
        guard next != presentation else { return false }
        presentation = next
        return true
    }

    func reconcile(sessionActive: Bool, checkPermissions: Bool, tick: @escaping () -> Void) {
        guard sessionActive || checkPermissions else { stop(); return }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in tick() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    deinit { stop() }
}

final class PendingUpdates {
    var check = false
    var presentation = false
    var relaunch: (() -> Void)?
    var message: String?
    private(set) var timer: Timer?

    // Sparkle owns its daily schedule. Retry only while startup or a callback is blocked.
    func reconcile(needsStart: Bool, drain: @escaping () -> Void) {
        guard check || presentation || relaunch != nil || message != nil
                || needsStart else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in drain() }
    }

    deinit { timer?.invalidate() }
}
