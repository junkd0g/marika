import SwiftUI
import UserNotifications

final class PocketPushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static let registered = Notification.Name("MarikaPocketPushRegistered")
    static let failed = Notification.Name("MarikaPocketPushFailed")

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        NotificationCenter.default.post(name: Self.registered, object: token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        NotificationCenter.default.post(name: Self.failed, object: error.localizedDescription)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

@main
struct MarikaPocketApp: App {
    @UIApplicationDelegateAdaptor(PocketPushDelegate.self) private var push
    @State private var state = AppState()
    #if DEBUG
    @State private var checkingRunner = false
    #endif
    var body: some Scene {
        WindowGroup {
            ContentView().environment(state)
            #if DEBUG
                .onAppear {
                    let arguments = ProcessInfo.processInfo.arguments
                    guard !checkingRunner, let flag = arguments.firstIndex(of: "--runner-device-check"),
                          arguments.indices.contains(flag + 1), let id = UUID(uuidString: arguments[flag + 1]) else { return }
                    checkingRunner = true
                    Task { await state.checkRunnerOnDevice(id) }
                }
            #endif
        }
    }
}
