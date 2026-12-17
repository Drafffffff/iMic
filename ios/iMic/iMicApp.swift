import SwiftUI
import UIKit

@main
struct iMicApp: App {
    @UIApplicationDelegateAdaptor(IMicApplicationDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--waveform-replay=") }) {
                WaveformDebugReplayRoot(selection: String(argument.dropFirst("--waveform-replay=".count)))
            } else if ProcessInfo.processInfo.arguments.contains("--ui-preview=sounds") {
                SoundPreviewRoot()
            } else {
                LiveApplicationView(link: appDelegate.link)
            }
            #else
            LiveApplicationView(link: appDelegate.link)
            #endif
        }
    }
}

final class IMicApplicationDelegate: NSObject, UIApplicationDelegate {
    let link = LinkClient()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // 仅在系统因 CoreBluetooth State Restoration 后台拉起应用时提前恢复 BLE 管理器，
        // 避免全新未配对首次启动触发蓝牙授权弹窗。
        if let centralIDs = launchOptions?[.bluetoothCentrals] as? [String],
           centralIDs.contains(BLEReconnectPolicy.restoreIdentifier) {
            IMicLog.write("iphone.ble", "application launched for Bluetooth state restoration")
            link.startForBackgroundBluetoothRestoration()
        }
        return true
    }
}

private struct LiveApplicationView: View {
    @ObservedObject private var link: LinkClient
    @StateObject private var session: SessionModel

    init(link: LinkClient) {
        _link = ObservedObject(wrappedValue: link)
        _session = StateObject(wrappedValue: SessionModel(link: link))
    }

    var body: some View {
        HomeView()
            .environmentObject(link)
            .environmentObject(session)
            .preferredColorScheme(.dark)
            .background {
                IdleScreenObserver(busy: session.phase == .listening || session.phase == .transcribing || session.isUploading,
                                   onActivity: { session.spectrumStore.wake() })
            }
    }
}
