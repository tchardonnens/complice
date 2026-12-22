import SwiftUI
import UserNotifications

@main
struct CompliceApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        // The server is public now; the share extension reads the same setting once the app has run.
        if sharedDefaults.string(forKey: "server") == tailnetServer { sharedDefaults.set(defaultServer, forKey: "server") }
        // A live location I was sharing goes on, also when iOS relaunched the app in the background for it.
        LocationSharing.shared.resume()
    }

    var body: some Scene {
        WindowGroup {
            LaunchReveal { RootView() }.tint(.ink)
        }
    }
}

/// Setup until there's a name and a couple code, and the partner is in (or they chose not to
/// wait), then the two tabs.
struct RootView: View {
    @AppStorage("name", store: sharedDefaults) private var name = ""
    @AppStorage("code", store: sharedDefaults) private var code = ""
    @AppStorage("setupPending", store: sharedDefaults) private var setupPending = false
    @AppStorage(AgeCheck.tooYoungKey, store: sharedDefaults) private var tooYoung = false

    var body: some View {
        Group {
            if tooYoung {
                TooYoungView()
            } else if name.isEmpty || code.count < 16 || setupPending {
                OnboardingView()
            } else {
                MainView()
            }
        }
        .task { await AgeCheck.run() }
    }
}

struct MainView: View {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    /// Reopens on the last tab; `-tab 1` at launch opens Photos (for Simulator screenshots).
    @AppStorage("tab") private var tab = 0
    @AppStorage("screenLock", store: sharedDefaults) private var screenLock = false
    @AppStorage("lockAfter", store: sharedDefaults) private var lockAfter = 0.0
    @State private var locked = sharedDefaults.bool(forKey: "screenLock")
    @State private var leftAt: Date?
    /// A Mac's QR code, opened by the Camera: asks before linking it.
    @State private var linkOffer: Linking.Offer?

    var body: some View {
        Group {
            if locked {
                LockScreen { locked = false }
            } else {
                TabView(selection: $tab) {
                    MoodTab()
                        .tabItem { Label("Mood", image: "ph.heart") }
                        .tag(0)
                    PhotosTab()
                        .tabItem { Label("Chat", image: "ph.chat-circle") }
                        .badge(model.unopened)
                        .tag(1)
                }
            }
        }
        // Not in front (the app switcher, Control Center): nothing of the conversation shows.
        .overlay { if !locked && scenePhase != .active { PrivacyCover() } }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                leftAt = .now
                if screenLock && lockAfter == 0 { lock() }
            case .active:
                if screenLock, let leftAt, Date.now.timeIntervalSince(leftAt) >= lockAfter { lock() }
                leftAt = nil
            default:
                break
            }
        }
        .environment(model)
        .onAppear { LocationSharing.shared.moved = { [model] id, location in model.showLocation(id, location) } }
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
        .onOpenURL { url in
            if let offer = Linking.Offer(url: url) { linkOffer = offer }
        }
        .confirmationDialog("Link a Mac?", isPresented: Binding(get: { linkOffer != nil }, set: { if !$0 { linkOffer = nil } }), titleVisibility: .visible, presenting: linkOffer) { offer in
            Button("Link Mac") { Task { await model.link(offer) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only link a Mac that's in front of you. It will get your messages and photos from now on, and can send as you.")
        }
        .alert("Mac Linked", isPresented: Binding(get: { model.linkMessage != nil }, set: { if !$0 { model.linkMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.linkMessage ?? "")
        }
        .alert("Something Went Wrong", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }
}

extension MainView {
    private func lock() {
        model.showSettings = false
        model.showSafetyNumber = false
        locked = true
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
