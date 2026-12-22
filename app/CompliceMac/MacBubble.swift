import SwiftUI

/// One message. Hovering shows Signal Desktop's quick actions beside it (react, reply, more);
/// a double click sends ❤️; the context menu has everything, including Copy.
struct MacBubble: View {
    enum Quote {
        case text(from: String, text: String, id: String)
        case gone
    }

    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let mine: Bool
    let showStatus: Bool
    /// The last of a group sent close together: it gets the tail-side corner and the time.
    let last: Bool
    let quote: Quote?
    let highlighted: Bool
    let onReply: () -> Void
    let onQuote: (String) -> Void
    @State private var hovering = false
    @State private var picking = false

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            if mine {
                Spacer(minLength: 120)
                actions
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if let quote { quoteView(quote) }
                content
                    .overlay(alignment: mine ? .bottomLeading : .bottomTrailing) { reactions }
                    .padding(.bottom, hasReactions ? 12 : 0)
                if last || showStatus { footer }
            }
            if !mine {
                actions
                Spacer(minLength: 120)
            }
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { react("❤️") }
        .contextMenu { menu }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    // MARK: Parts

    @ViewBuilder private var content: some View {
        if let item = message.shownMedia {
            MacMediaView(item: item)
        } else if let location = message.location {
            MacLocationView(message: message, location: location, mine: mine)
        } else if let count = jumboEmojiCount(message.text) {
            Text(message.text)
                .font(.system(size: 14 * jumboEmojiScale(count)))
                .scaleEffect(highlighted ? 1.08 : 1)
        } else {
            Text(message.text)
                .textSelection(.enabled)
                .font(.body)
                .foregroundStyle(mine ? Color(light: 0xFFFFFF, dark: 0x000000) : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(fill, in: shape)
                .overlay { if highlighted { shape.stroke(Color.accentColor, lineWidth: 2) } }
                .frame(maxWidth: 520, alignment: mine ? .trailing : .leading)
        }
    }

    private var fill: Color {
        if mine { return message.play ? .play : .ink }
        return Color(light: 0xE9E9EB, dark: 0x3A3A3C)
    }

    private var shape: UnevenRoundedRectangle {
        let big: CGFloat = 18, small: CGFloat = 5
        return mine
            ? UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: big, bottomTrailingRadius: last ? big : small, topTrailingRadius: big)
            : UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: last ? big : small, bottomTrailingRadius: big, topTrailingRadius: big)
    }

    private var hasReactions: Bool { message.myReaction != nil || message.theirReaction != nil }

    @ViewBuilder private var reactions: some View {
        if hasReactions {
            HStack(spacing: 2) {
                if let theirs = message.theirReaction { Text(theirs) }
                if let mine = message.myReaction, mine != message.theirReaction { Text(mine) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.regularMaterial, in: .capsule)
            .overlay(Capsule().stroke(.background, lineWidth: 2))
            .offset(x: mine ? -6 : 6, y: 14)
            .transition(.scale(scale: 0.3).combined(with: .opacity))
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 4) {
            Text(message.at, format: .dateTime.hour().minute())
            if mine && showStatus {
                Text("·")
                Text(status)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .contentTransition(.opacity)
        .animation(AppModel.motion, value: status)
    }

    private var status: String {
        if model.isSending(message) { return "Sending…" }
        if model.security?.queued.contains(message.id) == true { return "Waiting for a connection" }
        if message.seenAt != nil { return "Seen" }
        if message.deliveredAt != nil { return "Delivered" }
        return "Sent"
    }

    /// Signal Desktop's hover actions: react, reply, and the rest in a menu.
    private var actions: some View {
        HStack(spacing: 2) {
            Button { picking = true } label: { Image("ph.smiley").resizable().frame(width: 15, height: 15) }
                .help("React")
                .popover(isPresented: $picking, arrowEdge: .top) {
                    HStack(spacing: 4) {
                        ForEach(reactionChoices, id: \.self) { emoji in
                            Button { picking = false; react(emoji) } label: { Text(emoji).font(.title2) }
                                .buttonStyle(ReactionButtonStyle(selected: message.myReaction == emoji))
                        }
                    }
                    .padding(6)
                }
            Button(action: onReply) { Image("ph.arrow-bend-up-left").resizable().frame(width: 15, height: 15) }
                .help("Reply (⌘R replies to the last message)")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .opacity(hovering || picking ? 1 : 0)
    }

    @ViewBuilder private var menu: some View {
        Button("Reply", action: onReply)
        Menu("React") {
            ForEach(reactionChoices, id: \.self) { emoji in
                Button(message.myReaction == emoji ? "\(emoji) (remove)" : emoji) { react(emoji) }
            }
        }
        if let location = message.location {
            Button("Open in Maps") { NSWorkspace.shared.open(location.mapsURL) }
        } else if message.shownMedia == nil {
            copyButton
        }
        if model.mightBeLost(message) {
            Divider()
            Button("Send Again") { Task { await model.resend(message) } }
        }
        if model.canUnsend(message) {
            Divider()
            Button("Delete for Both of You", role: .destructive) { Task { await model.unsend(message) } }
        }
    }

    private var copyButton: some View {
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.text, forType: .string)
        }
    }

    private func react(_ emoji: String) {
        Task { await model.react(to: message, with: emoji) }
    }

    @ViewBuilder private func quoteView(_ quote: Quote) -> some View {
        switch quote {
        case .text(let from, let text, let id):
            Button { onQuote(id) } label: {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor).frame(width: 3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(from).font(.caption.weight(.semibold))
                        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 360, alignment: mine ? .trailing : .leading)
        case .gone:
            Text("The message this answers has disappeared")
                .font(.caption.italic())
                .foregroundStyle(.secondary)
        }
    }
}

private struct ReactionButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(4)
            .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: .circle)
            .scaleEffect(configuration.isPressed ? 1.3 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

/// The partner is typing: three dots that rise and fall in turn, as in Signal.
struct MacTypingBubble: View {
    @State private var phase = false

    var body: some View {
        HStack {
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle()
                        .frame(width: 7, height: 7)
                        .offset(y: phase ? -3 : 3)
                        .opacity(phase ? 1 : 0.4)
                        .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15), value: phase)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(light: 0xE9E9EB, dark: 0x3A3A3C), in: .rect(cornerRadius: 18))
            Spacer()
        }
        .onAppear { phase = true }
        .accessibilityLabel("Typing")
    }
}

/// A view-once photo in the conversation. Theirs opens in its own window on click; mine says
/// whether it was opened.
struct MacPhotoTile: View {
    @Environment(AppModel.self) private var model
    let photo: PhotoInfo
    let mine: Bool
    let open: () -> Void
    @State private var preview: PlatformImage?

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 120) }
            Button(action: open) {
                HStack(spacing: 10) {
                    ZStack {
                        if let preview {
                            Image(platformImage: preview).resizable().scaledToFill()
                        } else {
                            Image(opened ? "ph.eye-slash" : "ph.image").resizable().frame(width: 22, height: 22)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(.rect(cornerRadius: 10))
                    .background(.quaternary, in: .rect(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.callout.weight(.semibold))
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .padding(.trailing, 8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
                .overlay { if photo.play == true { RoundedRectangle(cornerRadius: 16).stroke(Color.play, lineWidth: 1.5) } }
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .help(canOpen ? "Open the photo" : "")
            if !mine { Spacer(minLength: 120) }
        }
        .task(id: photo.openedAt) {
            if replayable, photo.openedAt != nil { preview = await model.preview(photo) }
        }
    }

    private var opened: Bool { photo.openedAt != nil }
    private var replayable: Bool { photo.play == true && model.playOn }
    private var canOpen: Bool { !mine && (!opened || replayable) }

    private var title: String { mine ? "Photo" : "Photo from \(photo.from)" }

    private var subtitle: String {
        if mine { return opened ? "Opened" : "Not opened yet" }
        if replayable { return "Play Mood: click to view again" }
        return opened ? "Opened" : "Click to view once"
    }
}

/// My photo on its way up, then Retry or Delete if it didn't go.
struct MacUploadTile: View {
    @Environment(AppModel.self) private var model
    let upload: AppModel.Upload

    var body: some View {
        HStack {
            Spacer(minLength: 120)
            HStack(spacing: 10) {
                ZStack {
                    if let thumbnail = upload.thumbnail { Image(platformImage: thumbnail).resizable().scaledToFill() }
                }
                .frame(width: 44, height: 44)
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 10))
                if let failed = upload.failed {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not sent").font(.callout.weight(.semibold))
                        Text(failed).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Button("Retry") { Task { await model.retryUpload(upload) } }
                    Button("Delete", role: .destructive) { model.discardUpload(upload) }
                } else {
                    ProgressView().controlSize(.small)
                    Text("Sending…").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
        }
    }
}

/// A sticker or GIF in a message, at its own proportions, fetched and decrypted as it appears.
struct MacMediaView: View {
    @Environment(AppModel.self) private var model
    let item: Media

    var body: some View {
        Group {
            if let data = model.media[item.id] {
                AnimatedImage(data: data).scaledToFit()
            } else if model.mediaFailed.contains(item.id) {
                Button("Couldn't load. Click to try again") { Task { await model.loadMedia(item) } }
                    .buttonStyle(.link)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: item.kind == Media.gif ? 14 : 0))
        .task(id: item.id) { await model.loadMedia(item) }
    }

    /// At most 240 pt on its longer side.
    private var size: CGSize {
        let w = max(item.width ?? 240, 1), h = max(item.height ?? 240, 1)
        let scale = min(240 / max(w, h), 1.5)
        return CGSize(width: w * scale, height: h * scale)
    }
}

/// A location: a small map with the pin, and what it is under it. A live one follows the sender as
/// their phone sends where they are. A click opens it in Maps.
struct MacLocationView: View {
    let message: ChatMessage
    let location: Location
    let mine: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Button { NSWorkspace.shared.open(location.mapsURL) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    LocationMap(location: location, from: message.from, live: location.isSharing(at: context.date))
                        .frame(height: 140)
                        .allowsHitTesting(false)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(location.title(from: message.from, mine: mine, now: context.date))
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        if let detail = location.detail(now: context.date) {
                            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(width: 260)
                .background(Color(light: 0xE9E9EB, dark: 0x3A3A3C))
                .clipShape(.rect(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .help("Open in Maps")
        }
    }
}
