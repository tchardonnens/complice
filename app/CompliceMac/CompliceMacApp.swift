import SwiftUI
import UserNotifications

/// Complice for Mac: one window with a sidebar (the conversation, moods), menu commands with
/// keyboard shortcuts, photos by drag and drop or paste, notifications with a Dock badge, and the
/// partner's mood in the menu bar. It runs as a linked device of the iPhone (see `LinkView`).
@main
struct CompliceMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: MacAppDelegate
    @State private var model = AppModel()
    @State private var ui = MacUI()
    @AppStorage("linked", store: sharedDefaults) private var linked = false
    @AppStorage("menuBarMood", store: sharedDefaults) private var menuBarMood = true

    init() {
        if sharedDefaults.string(forKey: "server") == nil { sharedDefaults.set(defaultServer, forKey: "server") }
    }

    var body: some Scene {
        Window("Complice", id: "main") {
            Group {
                if linked {
                    MacMainView()
                } else {
                    LinkView { linked = true }
                }
            }
            .environment(model)
            .environment(ui)
        }
        .defaultSize(width: 940, height: 680)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { CompliceCommands(model: model, ui: ui, linked: linked) }

        // A view-once photo opens in its own window, as Preview would show it; closing it is done.
        WindowGroup("Photo", id: "photo", for: String.self) { $id in
            if let id { PhotoWindow(id: id).environment(model) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 760)
        .commandsRemoved()

        Settings {
            MacSettingsView()
                .environment(model)
                .environment(ui)
        }

        MenuBarExtra(isInserted: Binding(get: { linked && menuBarMood }, set: { menuBarMood = $0 })) {
            MenuBarMood()
                .environment(model)
        } label: {
            Text(model.partner?.mood ?? "♡")
        }
        .menuBarExtraStyle(.window)
    }
}

/// What the menus and the window share: which section shows, and requests from menu commands
/// that the conversation carries out (it owns the draft and the reply).
@MainActor @Observable
final class MacUI {
    enum Section: Hashable { case chat, mood }

    var section: Section? = .chat
    /// Bumped by a menu command; the conversation reacts.
    var choosePhoto = 0
    var pastePhoto = 0
    var replyToLast = 0
    var loveLast = 0
    var focusComposer = 0
}

struct CompliceCommands: Commands {
    let model: AppModel
    let ui: MacUI
    let linked: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {} // one conversation, one window
        CommandGroup(after: .pasteboard) {
            Button("Paste Photo") { show(.chat); ui.pastePhoto += 1 }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(!linked)
        }
        CommandMenu("Conversation") {
            Group {
                Button("New Message") { show(.chat); ui.focusComposer += 1 }
                    .keyboardShortcut("n")
                Button("Send Photo…") { show(.chat); ui.choosePhoto += 1 }
                    .keyboardShortcut("o")
                Divider()
                Button("Reply to Last Message") { show(.chat); ui.replyToLast += 1 }
                    .keyboardShortcut("r")
                Button("Love Last Message") { show(.chat); ui.loveLast += 1 }
                    .keyboardShortcut("l")
                Divider()
                Button("Play Mood") {
                    Task { model.playOn ? await model.stopPlay() : await model.startPlay() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Refresh") { Task { await model.retry() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            .disabled(!linked)
        }
        CommandGroup(after: .sidebar) {
            Button("Chat") { show(.chat) }.keyboardShortcut("1")
            Button("Mood") { show(.mood) }.keyboardShortcut("2")
            Divider()
        }
    }

    private func show(_ section: MacUI.Section) {
        ui.section = section
        openWindow(id: "main") // brings it forward, or back if it was closed
    }
}

/// Push plumbing, as on the iPhone: hands the APNs token to the server, and keeps quiet while
/// Complice is the active app (the live connection already shows everything).
final class MacAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        Task { try? await API.registerDevice(token: token, sandbox: sandbox) }
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("push registration failed: \(error)")
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { NSApp.isActive } ? [] : [.banner, .sound]
    }

    /// Clicking a notification brings the conversation forward.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { NSApp.activate() }
    }
}
