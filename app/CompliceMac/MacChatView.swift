import SwiftUI
import UniformTypeIdentifiers

/// The conversation, in the manner of Signal Desktop: bubbles that pop in with a spring and
/// dissolve when they vanish, actions that appear on hover, Return to send and Option-Return for
/// a new line, and photos dropped on the window, pasted, or chosen from a file.
///
/// A message counts as seen only while this window is the key window: a conversation left open
/// behind other apps doesn't start anything vanishing.
struct MacChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.openWindow) private var openWindow
    @State private var draft = ""
    @State private var replyingTo: ChatMessage?
    /// Bubbles on screen right now, so they count as seen as soon as the window becomes key.
    @State private var visible: Set<String> = []
    @State private var dropTargeted = false
    @State private var importing = false
    @State private var now = Date.now
    @State private var highlighted: String?
    @FocusState private var composerFocused: Bool

    private var active: Bool { activeState == .key }

    private enum Entry: Identifiable {
        case photo(PhotoInfo)
        case message(ChatMessage)

        var id: String {
            switch self {
            case .photo(let p): "p" + p.id
            case .message(let m): "m" + m.id
            }
        }

        var at: Date {
            switch self {
            case .photo(let p): p.at
            case .message(let m): m.at
            }
        }

        var message: ChatMessage? {
            if case .message(let m) = self { return m }
            return nil
        }
    }

    private var entries: [Entry] {
        let photos = model.thread.filter { !hasVanished(seenAt: $0.openedAt, play: $0.play == true, playOn: model.playOn, now: now) }
        return (photos.map(Entry.photo) + model.messages.map(Entry.message)).sorted { $0.at < $1.at }
    }

    var body: some View {
        VStack(spacing: 0) {
            conversation
            MacBanner()
            if let replyingTo { replyBar(replyingTo) }
            if let catchingUp = model.catchingUp {
                Label { Text(catchingUp) } icon: { ProgressView().controlSize(.mini) }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .transition(.opacity)
            }
            composer
        }
        .animation(AppModel.motion, value: replyingTo?.id)
        .animation(AppModel.motion, value: model.catchingUp)
        .background(.background)
        .navigationTitle(model.partnerKnown ?? "Complice")
        .toolbar { toolbar }
        .overlay { if dropTargeted { dropHint } }
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            for provider in providers { sendDropped(provider) }
            return !providers.isEmpty
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls { Task { await model.sendPhoto { readFile(url) } } }
        }
        .onPasteCommand(of: [.image, .fileURL]) { providers in
            for provider in providers { sendDropped(provider) }
        }
        .onChange(of: draft) { _, text in model.typed(text) }
        .onChange(of: active) { _, isActive in
            guard isActive else { return }
            for message in model.messages where visible.contains(message.id) { model.saw(message) }
        }
        .onChange(of: model.messages.map(\.id)) { _, ids in
            if let replyingTo, !ids.contains(replyingTo.id) { self.replyingTo = nil }
        }
        .onChange(of: ui.choosePhoto) { importing = true }
        .onChange(of: ui.pastePhoto) { pastePhoto() }
        .onChange(of: ui.focusComposer) { composerFocused = true }
        .onChange(of: ui.replyToLast) {
            if let last = model.messages.last(where: { $0.from != model.me }) ?? model.messages.last { reply(to: last) }
        }
        .onChange(of: ui.loveLast) {
            if let last = model.messages.last(where: { $0.from != model.me }) { Task { await model.react(to: last, with: "❤️") } }
        }
        .task {
            composerFocused = true
            while !Task.isCancelled {
                advanceClock()
                model.tickMessages()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.security?.identityChanged == true { IdentityNotice().padding(.bottom, 12) }
                    let entries = entries
                    let lastMine = model.messages.last { $0.from == model.me }?.id
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let previous = index > 0 ? entries[index - 1] : nil
                        let next = index + 1 < entries.count ? entries[index + 1] : nil
                        if previous.map({ !Calendar.current.isDate($0.at, inSameDayAs: entry.at) }) ?? true {
                            DayLabel(date: entry.at)
                        }
                        switch entry {
                        case .photo(let photo):
                            MacPhotoTile(photo: photo, mine: photo.from == model.me) { openWindow(id: "photo", value: photo.id) }
                                .padding(.vertical, 4)
                                .id(entry.id)
                                .transition(.bubble(mine: photo.from == model.me))
                        case .message(let message):
                            let joinsPrevious = previous?.message.map { clusters($0, message) } ?? false
                            let joinsNext = next?.message.map { clusters(message, $0) } ?? false
                            MacBubble(message: message, mine: message.from == model.me, showStatus: message.id == lastMine,
                                      last: !joinsNext, quote: quote(for: message.replyTo), highlighted: highlighted == message.id,
                                      onReply: { reply(to: message) },
                                      onQuote: { jump(to: $0, with: proxy) })
                                .padding(.top, joinsPrevious ? 2 : 8)
                                .id(entry.id)
                                .onAppear {
                                    visible.insert(message.id)
                                    if active { model.saw(message) }
                                }
                                .onDisappear { visible.remove(message.id) }
                                .transition(.bubble(mine: message.from == model.me))
                        }
                    }
                    ForEach(model.uploads) { upload in
                        MacUploadTile(upload: upload)
                            .padding(.vertical, 4)
                            .id(upload.id)
                            .transition(.bubble(mine: true))
                    }
                    if model.partnerTyping {
                        MacTypingBubble()
                            .padding(.top, 8)
                            .id("typing")
                            .transition(.bubble(mine: false))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: lastID, initial: true) { _, last in
                guard let last else { return }
                withAnimation(AppModel.motion) { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private var lastID: AnyHashable? {
        if model.partnerTyping { return AnyHashable("typing") }
        return model.uploads.last.map { AnyHashable($0.id) } ?? entries.last.map { AnyHashable($0.id) }
    }

    /// Moves the clock on only when that makes an opened photo vanish, so it dissolves.
    private func advanceClock() {
        let next = Date.now
        let changes = model.thread.contains {
            hasVanished(seenAt: $0.openedAt, play: $0.play == true, playOn: model.playOn, now: next)
                != hasVanished(seenAt: $0.openedAt, play: $0.play == true, playOn: model.playOn, now: now)
        }
        if changes { withAnimation(AppModel.vanish) { now = next } } else { now = next }
    }

    private func quote(for id: String?) -> MacBubble.Quote? {
        guard let id else { return nil }
        guard let original = model.messages.first(where: { $0.id == id }) else { return .gone }
        return .text(from: original.from == model.me ? "You" : original.from, text: original.summary, id: id)
    }

    private func jump(to id: String, with proxy: ScrollViewProxy) {
        withAnimation(AppModel.motion) { proxy.scrollTo("m" + id, anchor: .center) }
        highlighted = id
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeOut(duration: 0.4)) { if highlighted == id { highlighted = nil } }
        }
    }

    // MARK: Composer

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button { importing = true } label: {
                Image("ph.plus").resizable().frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("Send a view-once photo (⌘O). You can also drop or paste one.")
            .padding(.bottom, 7)

            TextField(model.playOn ? "Message, in Play Mood" : "Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($composerFocused)
                .onSubmit(send)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 18))
                .disabled(model.catchingUp != nil)

            Button(action: send) {
                Image("ph.arrow-circle-up-fill").resizable().frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(canSend ? Color.accentColor : Color.secondary)
            .disabled(!canSend)
            .help("Send (Return). Option-Return starts a new line.")
            .padding(.bottom, 3)
            .scaleEffect(canSend ? 1 : 0.85)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: canSend)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.catchingUp == nil
    }

    /// Shows the message at once, then sends it; if it can't go, the text comes back in the field.
    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        let replyTo = replyingTo?.id
        draft = ""
        replyingTo = nil
        model.stoppedTyping()
        let pending = withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { model.post(text, replyTo: replyTo) }
        Task { if !(await model.deliver(pending)) && draft.isEmpty { draft = text } }
    }

    private func reply(to message: ChatMessage) {
        replyingTo = message
        composerFocused = true
    }

    private func replyBar(_ message: ChatMessage) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(Color.accentColor).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Replying to \(message.from == model.me ? "yourself" : message.from)")
                    .font(.caption.weight(.semibold))
                Text(message.summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { replyingTo = nil } label: { Image("ph.x").resizable().frame(width: 12, height: 12) }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
        }
        .frame(height: 34)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Photos in

    private var dropHint: some View {
        RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 14))
            .overlay {
                Label("Drop to send a view-once photo", image: "ph.image")
                    .font(.title3.weight(.semibold))
                    .padding(14)
                    .background(.regularMaterial, in: .capsule)
            }
            .padding(10)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { importing = true } label: { Label("Send Photo", image: "ph.image") }
                .help("Send a view-once photo (⌘O)")
            Button {
                Task { model.playOn ? await model.stopPlay() : await model.startPlay() }
            } label: {
                Label(model.playOn ? "End Play Mood" : "Play Mood", image: model.playOn ? "ph.infinity-bold" : "ph.infinity")
            }
            .help(playHelp)
        }
    }

    private var playHelp: String {
        switch model.play.state {
        case "on": "Play Mood is on: photos can be opened again, messages stay until it ends. Click to end it."
        case "requested" where model.play.by == model.me: "Waiting for \(model.partnerName) to join Play Mood. Click to cancel."
        case "requested": "\(model.partnerName) invites you to Play Mood. Click to join."
        default: "Invite \(model.partnerName) to Play Mood"
        }
    }

    /// A dropped or pasted GIF goes as a GIF in the conversation; any other image as a view-once photo.
    private func sendDropped(_ provider: NSItemProvider) {
        Task {
            if provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier) || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let data = await imageData(from: provider), isAnimatedImage(data) {
                await model.sendGIF(data, replyTo: replyingTo?.id)
            } else {
                await model.sendPhoto { await imageData(from: provider) }
            }
        }
    }

    private func pastePhoto() {
        let board = NSPasteboard.general
        if let url = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first(where: { $0.isFileURL }) {
            Task { await model.sendPhoto { readFile(url) } }
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            Task { await model.sendPhoto { data } }
        } else {
            model.fail("Nothing was pasted", why: "The clipboard has no photo.")
        }
    }
}

/// An image file or image data from a drop or a paste.
private func imageData(from provider: NSItemProvider) async -> Data? {
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        let url: URL? = await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
        }
        if let url { return readFile(url) }
    }
    return await withCheckedContinuation { done in
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in done.resume(returning: data) }
    }
}

/// A file the user chose or dropped; the sandbox lets Complice read it while it has access.
private func readFile(_ url: URL) -> Data? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try? Data(contentsOf: url)
}

private struct DayLabel: View {
    let date: Date

    var body: some View {
        Text(date, format: Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.weekday(.wide).day().month().hour().minute())
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }
}

private struct IdentityNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image("ph.shield-warning-fill").resizable().frame(width: 20, height: 20).foregroundStyle(.orange)
            Text("\(model.partnerName)'s safety number changed. Nothing is sent or shown until you review it.")
                .font(.callout)
            Spacer()
            SettingsLink { Text("Review…") }
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 12))
    }
}

/// Connection problems and what didn't go through, with Retry, above the composer.
struct MacBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let failure = model.failure {
                row(icon: "ph.warning-circle", title: failure.what, detail: failure.why) {
                    if failure.retry != nil { Button("Retry") { Task { await model.retryFailure() } } }
                    Button("Dismiss") { model.dismissFailure() }
                }
            } else if let problem = model.connectionProblem {
                row(icon: "ph.wifi-slash", title: "Offline", detail: problem) {
                    Button(model.retrying ? "Retrying…" : "Retry") { Task { await model.retry() } }
                        .disabled(model.retrying)
                }
            }
        }
        .animation(AppModel.motion, value: model.failure)
        .animation(AppModel.motion, value: model.connectionProblem)
    }

    private func row(icon: String, title: String, detail: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(icon).resizable().frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            actions()
        }
        .padding(10)
        .background(.yellow.opacity(0.15), in: .rect(cornerRadius: 10))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: Motion

/// A bubble pops in from its own side with a spring, as in Signal Desktop, and dissolves away
/// (blurring as it fades) when it vanishes.
private struct Dissolve: ViewModifier {
    let amount: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: 10 * amount)
            .opacity(1 - amount)
            .scaleEffect(1 + 0.05 * amount)
    }
}

extension AnyTransition {
    static func bubble(mine: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .scale(scale: 0.82, anchor: mine ? .bottomTrailing : .bottomLeading)
                .combined(with: .opacity)
                .combined(with: .offset(y: 12)),
            removal: .modifier(active: Dissolve(amount: 1), identity: Dissolve(amount: 0))
        )
    }
}
