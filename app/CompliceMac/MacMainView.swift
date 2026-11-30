import SwiftUI

/// The window: a sidebar with the conversation and moods, as Signal Desktop and Messages lay it out,
/// and the selected one beside it.
struct MacMainView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        NavigationSplitView {
            List(selection: $ui.section) {
                ChatRow().tag(MacUI.Section.chat)
                MoodRow().tag(MacUI.Section.mood)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
        } detail: {
            switch ui.section ?? .chat {
            case .chat: MacChatView()
            case .mood: MacMoodView()
            }
        }
        .frame(minWidth: 640, minHeight: 440)
        .tint(model.playOn ? Color.play : Color.accentColor)
        // Live while the window is open: the socket, typing, and refreshes as things change.
        .task { await model.stayLive() }
        .onChange(of: badge, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        }
        .alert("Something Went Wrong", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }

    /// The Dock badge: the partner's messages not seen yet and their photos not opened.
    private var badge: Int {
        model.messages.filter { $0.from != model.me && $0.seenAt == nil }.count + model.unopened
    }
}

/// The partner's initial in a circle, as Signal shows a contact without a photo.
struct Avatar: View {
    let name: String
    var size: CGFloat = 36

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.play.gradient, in: .circle)
            .accessibilityHidden(true)
    }
}

private struct ChatRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Avatar(name: model.partnerName)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(model.partnerKnown ?? "Your partner").font(.headline)
                    if let mood = model.partner?.mood { Text(mood) }
                }
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            if unseen > 0 {
                Text(String(unseen))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: .capsule)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.vertical, 4)
        .animation(AppModel.motion, value: unseen)
    }

    private var unseen: Int { model.messages.filter { $0.from != model.me && $0.seenAt == nil }.count + model.unopened }

    private var preview: String {
        if model.partnerTyping { return "typing…" }
        if model.playOn { return "Play Mood is on" }
        guard let last = model.messages.last else { return "Messages disappear 30 s after they're seen" }
        return (last.from == model.me ? "You: " : "") + last.summary
    }
}

private struct MoodRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mood").font(.headline)
                if let partner = model.partner {
                    Text("\(partner.from) feels \(moodLabel(partner.mood).lowercased())")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image("ph.heart").resizable().frame(width: 20, height: 20)
        }
        .padding(.vertical, 4)
    }
}

/// Offers notifications in context, as the iPhone app does, and says when the server can't be reached.
private struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.canAskForNotifications {
                Button {
                    Task { await model.enableNotifications() }
                } label: {
                    Label("Turn On Notifications", image: "ph.bell")
                }
                .buttonStyle(.link)
            }
            if model.connectionProblem != nil {
                Label("Offline", image: "ph.wifi-slash")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }
}
