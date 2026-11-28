import SwiftUI

let defaultServer = "https://complice.thomascdnns.com"
/// Where the server lived while it was reachable only over Tailscale; saved settings move off it.
let tailnetServer = "https://complice.taild63b70.ts.net"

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
                        Image("ph.heart-fill")
                            .resizable()
                            .frame(width: heroSize, height: heroSize)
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
                .buttonStyle(.borderedProminent).foregroundStyle(Color(.systemBackground))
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
    @AppStorage("sendSound", store: sharedDefaults) private var sendSound = true
    @AppStorage("screenLock", store: sharedDefaults) private var screenLock = false
    @AppStorage("lockAfter", store: sharedDefaults) private var lockAfter = 0.0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirmLeave = false
    @State private var invite: String?
    @State private var makingInvite = false
    @Environment(AppModel.self) private var model

    /// Set once the partner's phone has joined; until then the setup code is what they need.
    private var partner: String? { model.security?.partner }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Name", value: name)
                } footer: {
                    Text("Your partner sees this name. It's set when your phone joins.")
                }

                if let partner {
                    Section {
                        if let invite {
                            Text(invite)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                            ShareLink("Send Invite to \(partner)", item: invite)
                        } else {
                            // The code comes from the server, so this can't be optimistic: it
                            // shows it's working instead of looking like the tap did nothing.
                            Button {
                                makingInvite = true
                                Task {
                                    invite = await model.makeInvite()
                                    makingInvite = false
                                }
                            } label: {
                                HStack {
                                    Text("New Invite for \(partner)'s Phone")
                                    Spacer()
                                    if makingInvite { ProgressView() }
                                }
                            }
                            .disabled(makingInvite)
                        }
                    } header: {
                        Text("Partner's Phone")
                    } footer: {
                        Text("If \(partner) reinstalls Complice or gets a new phone, send them a new invite. It works once, within a day, and replaces their old phone.")
                    }
                } else {
                    Section {
                        Text(code)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        ShareLink("Send Code to Partner", item: code)
                    } header: {
                        Text("Couple Code")
                    } footer: {
                        Text("Your partner chooses Join Partner and pastes it. It stops working once they've joined.")
                    }
                }

                Section {
                    NavigationLink {
                        SafetyNumberView()
                    } label: {
                        LabeledContent("Safety Number") {
                            if model.security?.identityChanged == true {
                                badge("Changed", icon: "ph.shield-warning-fill").foregroundStyle(.orange)
                            } else if model.security?.verified == true {
                                badge("Verified", icon: "ph.shield-check-fill").foregroundStyle(.green)
                            }
                        }
                    }
                } header: {
                    Text("End-to-End Encryption")
                } footer: {
                    Text("Moods and photos are encrypted on your phone with the Signal Protocol. The server stores them but can't read them.")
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

                if UIApplication.shared.supportsAlternateIcons {
                    Section("App Icon") { AppIconPicker() }
                }

                Section {
                    Toggle("Screen Lock", isOn: $screenLock).tint(.green) // the app tint is white in dark mode
                        .disabled(!canScreenLock && !screenLock)
                    if screenLock {
                        Picker("Lock After", selection: $lockAfter) {
                            Text("Immediately").tag(0.0)
                            Text("1 Minute").tag(60.0)
                            Text("5 Minutes").tag(300.0)
                            Text("15 Minutes").tag(900.0)
                            Text("1 Hour").tag(3600.0)
                        }
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text(canScreenLock
                        ? "Complice asks for Face ID or your passcode when it opens. The app switcher never shows the conversation."
                        : "Set a passcode on this iPhone to use Screen Lock. The app switcher never shows the conversation.")
                }

                Section {
                    Toggle("Sound When Sending", isOn: $sendSound).tint(.green)
                } footer: {
                    Text("A quiet sound as a message leaves. The silent switch mutes it.")
                }

                Section {
                    Toggle("New Photos as Background", isOn: Bindable(model).photoBackdrops).tint(.green)
                } header: {
                    Text("Play Mood")
                } footer: {
                    Text("While Play Mood is on, the newest photo either of you sends fills the conversation's background, and goes when Play Mood ends.")
                }

                Section("About") {
                    NavigationLink("What's New") { WhatsNewView() }
                    LabeledContent("Version", value: appVersion)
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
                    try? SecureChannel.reset()
                    code = ""
                }
            } message: {
                Text("This phone forgets its keys and your conversation. To rejoin, you'll need a new invite from your partner.")
            }
        }
    }

    /// A Label here would leave a wide gap between icon and text.
    private func badge(_ text: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(icon).resizable().frame(width: 17, height: 17)
            Text(text)
        }
    }
}

/// "1.4.0 (2611271627)": the version, then the TestFlight build.
private var appVersion: String {
    let info = Bundle.main.infoDictionary
    return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
}

/// Every version, newest first, from `changelog`.
struct WhatsNewView: View {
    var body: some View {
        List(changelog) { release in
            Section {
                ForEach(release.notes, id: \.self) { note in
                    Text(note)
                }
            } header: {
                HStack {
                    Text(release.version)
                    Spacer()
                    Text(release.date)
                }
            }
        }
        .navigationTitle("What's New")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The safety number: 60 digits both phones derive from the two identity keys. Equal digits on
/// both phones mean no one, the server included, sits in the middle.
struct SafetyNumberView: View {
    @Environment(AppModel.self) private var model
    @State private var number: String?
    @State private var confirmAccept = false

    var body: some View {
        Form {
            Section {
                if let number {
                    let groups = stride(from: 0, to: number.count, by: 5).map {
                        String(number.dropFirst($0).prefix(5))
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(groups.indices, id: \.self) { Text(groups[$0]).font(.title3.monospacedDigit()) }
                    }
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Safety number \(groups.joined(separator: " "))")
                } else {
                    Text("Available once you and \(model.partnerName) have exchanged a mood or a photo.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Compare these numbers with \(model.partnerName)'s phone, side by side. If they match, your moods and photos can only be read on your two phones.")
            }

            if model.security?.identityChanged == true {
                Section {
                    Button("Accept New Safety Number", role: .destructive) { confirmAccept = true }
                } header: {
                    Label("\(model.partnerName)'s safety number changed", image: "ph.shield-warning")
                } footer: {
                    Text("This happens when \(model.partnerName) reinstalls Complice or gets a new phone. Compare the new number with theirs before accepting. Until then, nothing is sent or received.")
                }
            } else if number != nil {
                Section {
                    Button(model.security?.verified == true ? "Clear Verification" : "Mark as Verified") {
                        Task { await model.setVerified(!(model.security?.verified ?? false)) }
                    }
                }
            }
        }
        .navigationTitle("Safety Number")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.security?.identityChanged) { number = try? SecureChannel.safetyNumber() }
        .confirmationDialog("Accept the new safety number?", isPresented: $confirmAccept, titleVisibility: .visible) {
            Button("Accept", role: .destructive) { Task { await model.acceptNewIdentity() } }
        } message: {
            Text("Only accept if it matches \(model.partnerName)'s phone.")
        }
    }
}

/// Shown at the top of both tabs while the partner's identity change awaits review.
struct IdentityChangedNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.security?.identityChanged == true {
            HStack(spacing: 10) {
                Image("ph.shield-warning-fill").foregroundStyle(.orange)
                Text("\(model.partnerName)'s safety number changed. Nothing is sent until you review it.")
                    .font(.footnote)
                Spacer(minLength: 0)
                Button("Review") { model.showSafetyNumber = true }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(10)
            .background(.orange.opacity(0.12), in: .rect(cornerRadius: 12))
        }
    }
}
