import SwiftUI

let defaultServer = "https://complice.taild63b70.ts.net"

/// First launch: who you are and which couple you belong to. Saved only on "Get Started".
struct OnboardingView: View {
    @AppStorage("name", store: sharedDefaults) private var savedName = ""
    @AppStorage("code", store: sharedDefaults) private var savedCode = ""
    @AppStorage("server", store: sharedDefaults) private var savedServer = defaultServer

    enum Mode { case start, join }
    @State private var name = ""
    @State private var mode = Mode.start
    @State private var newCode = UUID().uuidString
    @State private var joinCode = ""
    @State private var server = ""
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = 72

    private var code: String { mode == .start ? newCode : joinCode.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && code.count >= 16 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "heart.circle.fill")
                            .font(.system(size: heroSize))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text("Welcome to Complice").font(.title.bold())
                        Text("Share how you feel and view-once photos with your partner.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                Section("Your Name") {
                    TextField("Name", text: $name)
                        .textContentType(.givenName)
                }

                Section {
                    Picker("Couple", selection: $mode) {
                        Text("Start New").tag(Mode.start)
                        Text("Join Partner").tag(Mode.join)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())

                    if mode == .start {
                        Text(newCode)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        ShareLink("Send Code to Partner", item: newCode)
                    } else {
                        TextField("Paste your partner's code", text: $joinCode)
                            .font(.callout.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("Couple")
                } footer: {
                    Text(mode == .start
                        ? "Send this code to your partner. They choose Join Partner and paste it."
                        : "Your partner finds their code in Complice › Settings.")
                }

                Section {
                    DisclosureGroup("Server") {
                        TextField(defaultServer, text: $server)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } footer: {
                    Text("Leave as is unless you run your own server.")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    savedServer = server.isEmpty ? defaultServer : server
                    savedCode = code
                    savedName = name.trimmingCharacters(in: .whitespaces)
                } label: {
                    Text("Get Started").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!ready)
                .padding()
                .background(.bar)
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage("name", store: sharedDefaults) private var name = ""
    @AppStorage("code", store: sharedDefaults) private var code = ""
    @AppStorage("server", store: sharedDefaults) private var server = defaultServer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirmLeave = false

    var body: some View {
        NavigationStack {
            Form {
                Section("You") {
                    TextField("Name", text: $name)
                        .textContentType(.givenName)
                }

                Section {
                    Text(code)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    ShareLink("Send Code to Partner", item: code)
                } header: {
                    Text("Couple Code")
                } footer: {
                    Text("You and your partner use the same code. Keep it private: anyone with it can join your couple.")
                }

                Section {
                    Button("Open Notification Settings") {
                        openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Complice notifies you when your partner sends a photo.")
                }

                Section("Server") {
                    TextField(defaultServer, text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Button("Leave Couple", role: .destructive) { confirmLeave = true }
                } footer: {
                    Text("Takes you back to setup so you can start or join another couple.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Leave this couple?", isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("Leave Couple", role: .destructive) {
                    dismiss()
                    code = ""
                }
            } message: {
                Text("You'll need your partner's code to rejoin.")
            }
        }
    }
}
