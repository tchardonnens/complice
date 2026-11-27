import SwiftUI
import UserNotifications

@main
struct CompliceApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        // The server is public now; the share extension reads the same setting once the app has run.
        if sharedDefaults.string(forKey: "server") == tailnetServer { sharedDefaults.set(defaultServer, forKey: "server") }
    }

    var body: some Scene {
        WindowGroup {
            RootView().tint(.ink)
        }
    }
}

/// Setup until there's a name and a couple code, then the two tabs.
struct RootView: View {
    @AppStorage("name", store: sharedDefaults) private var name = ""
    @AppStorage("code", store: sharedDefaults) private var code = ""

    var body: some View {
        if name.isEmpty || code.count < 16 {
            OnboardingView()
        } else {
            MainView()
        }
    }
}

struct MainView: View {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    /// Reopens on the last tab; `-tab 1` at launch opens Photos (for Simulator screenshots).
    @AppStorage("tab") private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            MoodTab()
                .tabItem { Label("Mood", image: "ph.heart") }
                .tag(0)
            PhotosTab()
                .tabItem { Label("Chat", image: "ph.chat-circle") }
                .badge(model.unopened)
                .tag(1)
        }
        .environment(model)
        // Live only while active: leaving the foreground cancels the task, which closes the socket.
        .task(id: scenePhase) {
            if scenePhase == .active { await model.stayLive() }
        }
        .sheet(isPresented: $model.showSettings, onDismiss: { Task { await model.refresh() } }) {
            SettingsView().environment(model) // sheets don't inherit the TabView's environment
        }
        .sheet(isPresented: $model.showSafetyNumber) {
            NavigationStack {
                SafetyNumberView()
                    .toolbar { Button("Done") { model.showSafetyNumber = false } }
            }
            .environment(model)
        }
        .alert("Something Went Wrong", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }
}

/// Push plumbing: hands the APNs token to the server. Pushes stay silent while the app is open,
/// since the live event stream already updates the screen.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        #if DEBUG
        let sandbox = true // Xcode installs get sandbox APNs tokens; TestFlight/App Store get production ones
        #else
        let sandbox = false
        #endif
        Task { try? await API.registerDevice(token: token, sandbox: sandbox) }
    }

    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("push registration failed: \(error)")
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [] // app is open: no banner, sound, or Notification Center entry
    }
}
