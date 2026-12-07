import CoreImage.CIFilterBuiltins
import SwiftUI

/// First launch, in the style of Apple's own setup: a welcome, your name, then start a couple or
/// join one. Pairing happens here, so a wrong code or a name that's taken is said on the spot.
/// Whoever starts waits on the last screen, with the code to share, until the partner's phone is in.
struct OnboardingView: View {
    enum Step: Hashable { case name, choose, join, waiting }
    /// Shared with each step as an observable object: a screen pushed on the stack doesn't refresh
    /// from this view's own @State.
    @State private var flow = SetupFlow()
    @State private var editingServer = false
    @State private var serverField = ""
    @AppStorage("server", store: sharedDefaults) private var savedServer = defaultServer
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = 80

    var body: some View {
        NavigationStack(path: $flow.path) {
            welcome
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .name: NameStep(flow: flow)
                    case .choose: ChooseStep(flow: flow)
                    case .join: JoinStep(flow: flow)
                    case .waiting: WaitingForPartner(flow: flow)
                    }
                }
        }
        // A QR code scanned with the Camera, or a shared link: the code is filled in.
        .onOpenURL { flow.open($0) }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Spacer()
            Image("ph.heart-fill")
                .resizable()
                .frame(width: heroSize, height: heroSize)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Welcome to Complice")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("Share how you feel, messages and view-once photos with your partner, encrypted end to end.")
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Spacer()
            // Literal links: Markdown links in a Text only work in a string literal.
            Text("By continuing, you confirm you're 13 or older and agree to the [Terms of Use](https://github.com/tchardonnens/complice/blob/main/TERMS.md) and [Privacy Policy](https://github.com/tchardonnens/complice/blob/main/PRIVACY.md).")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 32)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                SetupButton(title: "Continue") { flow.path.append(.name) }
                Button("Use Your Own Server") {
                    serverField = savedServer == defaultServer ? "" : savedServer
                    editingServer = true
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)
        }
        .alert("Your Own Server", isPresented: $editingServer) {
            TextField(defaultServer, text: $serverField)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let typed = serverField.trimmingCharacters(in: .whitespaces)
                savedServer = typed.isEmpty ? defaultServer : typed
            }
        } message: {
            Text("Leave it empty to use Complice's server. You and your partner need the same one.")
        }
    }
}

/// Where setup is, shared by its screens; it saves to the app group as RootView expects.
@Observable @MainActor
final class SetupFlow {
    var path: [OnboardingView.Step] = []
    var name = ""
    var joinCode = ""
    var working = false
    var problem: String?

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    var typedCode: String { CoupleCode.normalize(joinCode) }
    var savedCode: String { sharedDefaults.string(forKey: "code") ?? "" }

    init() {
        // Reopened while waiting for the partner: straight back to that screen.
        if sharedDefaults.bool(forKey: "setupPending"), SecureChannel.isPaired, savedCode.count >= 16 {
            name = sharedDefaults.string(forKey: "name") ?? ""
            path = [.waiting]
        }
    }

    func open(_ url: URL) {
        guard let code = CoupleCode.code(from: url), !SecureChannel.isPaired else { return }
        joinCode = code
        problem = nil
        path = trimmedName.isEmpty ? [.name] : [.name, .join]
    }

    func nameDone() {
        guard !trimmedName.isEmpty else { return }
        path.append(joinCode.isEmpty ? .choose : .join)
    }

    func join() {
        guard typedCode.count >= 16, !working else { return }
        Task { await setUp(code: typedCode, joining: true) }
    }

    /// Saves who I am and pairs this phone with the server, then waits for the partner. A refusal
    /// leaves the code unsaved and says why, on the same screen.
    func setUp(code: String, joining: Bool) async {
        working = true
        problem = nil
        defer { working = false }
        sharedDefaults.set(true, forKey: "setupPending") // before the code, so the app doesn't open while pairing
        sharedDefaults.set(trimmedName, forKey: "name")
        sharedDefaults.set(code, forKey: "code")
        do {
            try await SecureChannel.pairIfNeeded(join: joining)
            try await SecureChannel.publishKeys()
            path.append(.waiting)
        } catch {
            sharedDefaults.set("", forKey: "code")
            problem = Self.explain(error, joining: joining)
        }
    }

    /// The partner is in, or they chose not to wait: the app opens.
    func finish() {
        sharedDefaults.set(false, forKey: "setupPending")
    }

    /// Back from waiting to choose again: this phone forgets the couple it started.
    func startOver() {
        try? SecureChannel.reset()
        sharedDefaults.set("", forKey: "code")
        problem = nil
        path = [.name, .choose]
    }

    static func explain(_ error: Error, joining: Bool) -> String {
        if let url = error as? URLError, [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut].contains(url.code) {
            return "Can't reach Complice. Check your internet connection and try again."
        }
        guard let failure = error as? API.Failure else { return error.localizedDescription }
        let said = failure.errorDescription ?? ""
        switch failure.status {
        case 403 where joining: return "No couple uses this code. Check it with your partner, or ask them to send it again."
        case 403: return "This server isn't taking new couples right now."
        case 409 where said.contains("name"): return "Your partner already uses this name. Choose a different one."
        case 409 where said.contains("two people"): return "This couple already has two people."
        case 409: return "This code doesn't work any more. Ask your partner for a new invite in Settings."
        default: return said.isEmpty ? error.localizedDescription : said
        }
    }
}

private struct NameStep: View {
    @Bindable var flow: SetupFlow
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("Your Name", text: $flow.name)
                    .textContentType(.givenName)
                    .submitLabel(.continue)
                    .focused($focused)
                    .onSubmit(flow.nameDone)
            } footer: {
                Text("Your partner sees this name. You each need a different one.")
            }
        }
        .navigationTitle("What's Your Name?")
        .safeAreaInset(edge: .bottom) { SetupButton(title: "Continue", enabled: !flow.trimmedName.isEmpty, action: flow.nameDone) }
        .onAppear { focused = true }
    }
}

private struct ChooseStep: View {
    let flow: SetupFlow

    var body: some View {
        Form {
            Section {
                Button { Task { await flow.setUp(code: CoupleCode.make(), joining: false) } } label: {
                    choice("Start a New Couple", detail: "You get a code to send to your partner.", icon: "ph.plus")
                }
                Button { flow.problem = nil; flow.path.append(.join) } label: {
                    choice("I Have a Code", detail: "Your partner started and sent you a code.", icon: "ph.key")
                }
            } footer: {
                if let problem = flow.problem { Text(problem).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Your Couple")
        .disabled(flow.working)
        .overlay { if flow.working { ProgressView().controlSize(.large) } }
    }

    private func choice(_ title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 14) {
            Image(icon).resizable().frame(width: 28, height: 28).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }
}

private struct JoinStep: View {
    @Bindable var flow: SetupFlow
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("XXXX-XXXX-XXXX-XXXX", text: $flow.joinCode)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.join)
                    .focused($focused)
                    .onSubmit(flow.join)
                PasteButton(payloadType: String.self) { pasted in
                    if let text = pasted.first { flow.joinCode = CoupleCode.normalize(text) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Type or paste the code your partner sent you. Side by side? Point your iPhone's Camera at the QR code on their screen.")
                    if let problem = flow.problem { Text(problem).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("Enter the Code")
        .safeAreaInset(edge: .bottom) {
            SetupButton(title: "Join", enabled: flow.typedCode.count >= 16, working: flow.working, action: flow.join)
        }
        .onAppear { if flow.joinCode.isEmpty { focused = true } }
    }
}

/// The big button at the bottom of each setup screen.
private struct SetupButton: View {
    let title: String
    var enabled = true
    var working = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(working ? 0 : 1)
                if working { ProgressView() }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .foregroundStyle(Color(.systemBackground)) // the tint is white in dark mode
        .disabled(!enabled || working)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// Last step for whoever started: the code to share, until the partner's phone has joined.
private struct WaitingForPartner: View {
    let flow: SetupFlow

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    Text("Waiting for Your Partner").font(.title2.bold())
                    Text("Send them this code. When they choose I Have a Code and enter it, you're both in.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                CoupleCodeCard(code: flow.savedCode)
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Waiting…").foregroundStyle(.secondary)
                }
                Button("Use a Different Code", action: flow.startOver).font(.footnote)
            }
            .padding(24)
        }
        .navigationBarBackButtonHidden()
        .safeAreaInset(edge: .bottom) {
            Button("Continue Without Waiting", action: flow.finish).padding(.bottom, 8)
        }
        // A joiner's partner is already there: this passes at once and opens the app.
        .task {
            while !Task.isCancelled {
                if (try? await API.partnerKeys()) != nil { return flow.finish() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

/// The couple code, large, with its QR code and Share: in setup and in Settings until the partner joins.
struct CoupleCodeCard: View {
    let code: String

    var body: some View {
        VStack(spacing: 16) {
            if let qr = qrImage {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 180, height: 180)
                    .padding(12)
                    .background(.white, in: .rect(cornerRadius: 16))
                    .accessibilityLabel("QR code of your couple code")
            }
            Text(code)
                .font(.title3.monospaced().weight(.semibold))
                .textSelection(.enabled)
            ShareLink("Share Code", item: "Join me on Complice! Open the app, choose I Have a Code and enter: \(code)")
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
    }

    /// A `complice://join` link: the iPhone's Camera recognizes it and opens Complice with the code.
    private var qrImage: UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(CoupleCode.link(code).absoluteString.utf8)
        guard let output = filter.outputImage, let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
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
                        CoupleCodeCard(code: code).padding(.vertical, 8)
                    } header: {
                        Text("Couple Code")
                    } footer: {
                        Text("Your partner chooses I Have a Code and enters it, or points their iPhone's Camera at the QR code. It stops working once they've joined.")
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

                LinkedDevicesSection()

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
                    LegalLinks()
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
                    Text("Takes you back to setup so you can start or join another couple. It also blocks: your partner can't reach this phone again unless you join them with a new invite.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Leave this couple?", isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("Leave Couple", role: .destructive) {
                    Task {
                        // An older server answers 404 and an offline phone can't reach it: this phone still forgets everything.
                        try? await API.leave()
                        dismiss()
                        try? SecureChannel.reset()
                        code = ""
                    }
                }
            } message: {
                Text("This phone forgets its keys and your conversation, and the server deletes everything it keeps about this phone. To rejoin, you'll need a new invite from your partner.")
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

struct SettingsButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.showSettings = true } label: { Label("Settings", image: "ph.gear-six") }
    }
}

/// My Mac (or other linked devices): each gets every message too. Linking starts on the Mac, which
/// shows a QR code for this iPhone's Camera.
struct LinkedDevicesSection: View {
    @Environment(AppModel.self) private var model
    @State private var unlinking: DeviceRef?

    var body: some View {
        Section {
            ForEach(model.linkedDevices, id: \.self) { device in
                LabeledContent((device.label ?? "").isEmpty ? "Mac" : device.label ?? "Mac") {
                    Button("Unlink", role: .destructive) { unlinking = device }
                        .buttonStyle(.borderless)
                }
            }
            if model.linkedDevices.isEmpty {
                Text("No Mac linked").foregroundStyle(.secondary)
            }
        } header: {
            Text("Linked Devices")
        } footer: {
            Text("To use Complice on your Mac, open it there and point this iPhone's Camera at the code it shows. Your Mac gets your messages from then on, with the same safety number.")
        }
        .confirmationDialog("Unlink this device?", isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }), titleVisibility: .visible, presenting: unlinking) { device in
            Button("Unlink", role: .destructive) { Task { await model.unlink(device) } }
        } message: { _ in
            Text("It stops getting your messages, and has to be linked again to use Complice.")
        }
    }
}
