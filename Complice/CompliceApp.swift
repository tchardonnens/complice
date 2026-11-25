import SwiftUI
import UserNotifications
import WidgetKit

@main
struct CompliceApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

/// Push plumbing: hands the APNs token to the server and shows banners while the app is open.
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
        Task { try? await PokesAPI.registerDevice(token: token, sandbox: sandbox) }
    }

    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("push registration failed: \(error)")
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

struct ContentView: View {
    @AppStorage("server", store: sharedDefaults) private var server = "https://complice.taild63b70.ts.net"
    @AppStorage("code", store: sharedDefaults) private var code = ""
    @AppStorage("name", store: sharedDefaults) private var name = ""
    @Environment(\.scenePhase) private var scenePhase

    @State private var partner: Poke?
    @State private var photos: [PhotoInfo] = []
    @State private var sentPhotos: [PhotoInfo] = []
    @State private var note = ""
    @State private var sent: String?
    @State private var error: String?
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    partnerCard
                    PhotosSection(pending: photos, sent: sentPhotos) { await refresh() }
                    TextField("Add a note (optional)", text: $note)
                        .textFieldStyle(.roundedBorder)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96))], spacing: 12) {
                        ForEach(moods, id: \.emoji) { mood in
                            Button { Task { await send(mood.emoji) } } label: {
                                VStack(spacing: 4) {
                                    Text(mood.emoji).font(.system(size: 40))
                                    Text(mood.label).font(.caption).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, minHeight: 88)
                                .background(.pink.opacity(sent == mood.emoji ? 0.3 : 0.08), in: .rect(cornerRadius: 16))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Send \(mood.label)")
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                }
                .padding()
            }
            .navigationTitle("Complice")
            .toolbar {
                Button("Settings", systemImage: "gearshape") { showSettings = true }
            }
            .refreshable { await refresh() }
            .sensoryFeedback(.success, trigger: sent)
            .sheet(isPresented: $showSettings, onDismiss: { Task { await refresh() } }) { settings }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await refresh() }
        }
        .onAppear { if code.isEmpty { showSettings = true } }
    }

    private var partnerCard: some View {
        VStack(spacing: 6) {
            if let partner {
                Text(partner.mood).font(.system(size: 72))
                Text("\(partner.from) feels \(moodLabel(partner.mood).lowercased())").font(.headline)
                if !partner.note.isEmpty { Text(partner.note).italic() }
                Text(partner.at, style: .relative).font(.caption).foregroundStyle(.secondary) + Text(" ago").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("💌").font(.system(size: 72))
                Text("No poke from your partner yet").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.pink.opacity(0.12), in: .rect(cornerRadius: 24))
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://complice.taild63b70.ts.net", text: $server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Server") }
                Section {
                    TextField("Shared secret, 16+ letters/digits", text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Generate a new code") { code = UUID().uuidString }
                    if code.count >= 16 { ShareLink("Send code to my partner", item: code) }
                } header: { Text("Couple code") } footer: { Text("One of you generates it and sends it; both enter the same code.") }
                Section { TextField("Your name", text: $name) } header: { Text("You") }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { showSettings = false } }
        }
    }

    private func send(_ mood: String) async {
        do {
            try await PokesAPI.send(mood: mood, note: note)
            note = ""
            sent = mood
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func refresh() async {
        do {
            async let poke = PokesAPI.partner()
            async let pending = PokesAPI.pendingPhotos()
            async let sent = PokesAPI.sentPhotos()
            (partner, photos, sentPhotos) = try await (poke, pending, sent)
            error = nil
            // Settings work, so register for pushes; the server ignores a token it already has.
            if (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true {
                UIApplication.shared.registerForRemoteNotifications()
            }
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
