import SwiftUI

/// Complice › Settings… (⌘,): general options, the safety number, and What's New.
struct MacSettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", image: "ph.gear-six") }
            PrivacySettings().tabItem { Label("Privacy", image: "ph.shield-check-fill") }
            WhatsNew().tabItem { Label("What's New", image: "ph.info") }
            NavigationStack {
                Form { LegalLinks() }.formStyle(.grouped)
            }
            .tabItem { Label("About", image: "ph.key") }
        }
        .frame(width: 520, height: 420)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("name", store: sharedDefaults) private var name = ""
    @AppStorage("menuBarMood", store: sharedDefaults) private var menuBarMood = true
    @AppStorage("linked", store: sharedDefaults) private var linked = false
    @State private var confirmUnlink = false

    var body: some View {
        Form {
            LabeledContent("You", value: name.isEmpty ? "Not linked yet" : name)
            LabeledContent("Partner", value: model.partnerKnown ?? "Not known yet")
            Toggle("Show your partner's mood in the menu bar", isOn: $menuBarMood)
            if model.notificationsDenied {
                LabeledContent("Notifications") {
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            } else if model.canAskForNotifications {
                LabeledContent("Notifications") {
                    Button("Turn On") { Task { await model.enableNotifications() } }
                }
            }
            if linked {
                Section {
                    Button("Unlink This Mac…", role: .destructive) { confirmUnlink = true }
                } footer: {
                    Text("This Mac stops getting your messages and forgets its keys. Link it again from the code it shows.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Unlink this Mac?", isPresented: $confirmUnlink) {
            Button("Unlink", role: .destructive) { Task { await unlink() } }
        }
    }

    private func unlink() async {
        try? await API.unlink(SecureChannel.deviceNumber)
        try? SecureChannel.reset()
        linked = false
    }
}

private struct PrivacySettings: View {
    @Environment(AppModel.self) private var model
    @State private var number: String?

    var body: some View {
        Form {
            Section {
                if let number {
                    Text(number)
                        .font(.system(.title3, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 6)
                } else {
                    Text("Shows once \(model.partnerName)'s keys are known.").foregroundStyle(.secondary)
                }
                if model.security?.identityChanged == true {
                    Button("I Compared It: Trust the New Number") { Task { await model.acceptNewIdentity(); load() } }
                } else {
                    Toggle("Verified in person", isOn: Binding(
                        get: { model.security?.verified == true },
                        set: { verified in Task { await model.setVerified(verified) } }))
                }
            } header: {
                Text("Safety Number")
            } footer: {
                Text("The same on your iPhone and this Mac. Compare it with \(model.partnerName)'s: equal numbers mean nobody can read your messages but the two of you.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private func load() { number = try? SecureChannel.safetyNumber() }
}

private struct WhatsNew: View {
    var body: some View {
        List(changelog) { release in
            VStack(alignment: .leading, spacing: 4) {
                Text("\(release.version) · \(release.date)").font(.headline)
                ForEach(release.notes, id: \.self) { Text($0).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 4)
        }
    }
}
