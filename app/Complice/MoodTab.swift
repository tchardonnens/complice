import SwiftUI

struct MoodTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage("myMood", store: sharedDefaults) private var myMood = ""
    @State private var note = ""
    @State private var emoji = ""
    @FocusState private var focused: Bool
    @ScaledMetric(relativeTo: .title) private var emojiFieldSize = 34

    var body: some View {
        NavigationStack {
            List {
                if model.security?.identityChanged == true {
                    Section { IdentityChangedNotice() }
                }

                Section {
                    if let partner = model.partner {
                        PartnerMood(mood: partner)
                            .id(partner.at) // a new mood transitions in instead of mutating in place
                            .transition(.blurReplace)
                    } else {
                        ContentUnavailableView(
                            "No Mood Yet",
                            image: "ph.heart",
                            description: Text("When your partner shares how they feel, it shows up here.")
                        )
                    }
                } header: {
                    Text(model.partner.map { "\($0.from)'s Mood" } ?? "Your Partner")
                }

                Section {
                    HStack(alignment: .top, spacing: 10) {
                        TextField("🙂", text: $emoji)
                            .font(.system(size: emojiFieldSize))
                            .multilineTextAlignment(.center)
                            .frame(width: 56, height: 56)
                            .background(Color(.tertiarySystemFill), in: .circle)
                            .onChange(of: emoji) { _, typed in
                                let kept = lastEmoji(typed)
                                if kept != typed { emoji = kept }
                            }
                            .accessibilityLabel("Emoji")
                            .accessibilityHint("Type any emoji, from the emoji keyboard")
                        TextField("Write anything (optional)", text: $note, axis: .vertical)
                            .lineLimit(1...8)
                            .padding(.vertical, 6)
                    }
                    .focused($focused)
                    Button { Task { await send(emoji) } } label: { Label("Share", image: "ph.paper-plane-tilt") }
                    .disabled(emoji.isEmpty)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
                        ForEach(moodOptions, id: \.emoji) { option in
                            MoodButton(option: option, isCurrent: option.emoji == myMood) {
                                Task { await send(option.emoji) }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("How Are You Feeling?")
                } footer: {
                    Text("Pick any emoji and write what you like, or tap a mood to share it at once. Your partner sees it here and on their widget.")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { ConnectionBanner().padding(.bottom, 6) }
            .navigationTitle("Mood")
            .toolbar { SettingsButton() }
            .refreshable { await model.refresh() }
            .sensoryFeedback(.success, trigger: model.sentCount)
        }
    }

    /// Clears the fields at once; if it doesn't go through, the banner's Retry sends the same mood
    /// and note again.
    private func send(_ emoji: String) async {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = ""
        self.emoji = ""
        focused = false
        await model.sendMood(emoji, note: note)
    }
}

private struct PartnerMood: View {
    let mood: Mood
    @ScaledMetric(relativeTo: .largeTitle) private var emojiSize = 64

    var body: some View {
        HStack(spacing: 16) {
            Text(mood.mood)
                .font(.system(size: emojiSize))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                // A custom emoji has no label: the note, if any, becomes the title.
                let label = moodLabel(mood.mood)
                if !label.isEmpty || !mood.note.isEmpty {
                    Text(label.isEmpty ? mood.note : label)
                        .font(.title2.bold())
                }
                if !label.isEmpty && !mood.note.isEmpty {
                    Text(mood.note)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                Text(mood.at, format: .relative(presentation: .named))
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct MoodButton: View {
    let option: (emoji: String, label: String)
    let isCurrent: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .title) private var emojiSize = 34
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            VStack(spacing: 4) {
                Text(option.emoji)
                    .font(.system(size: emojiSize))
                    .keyframeAnimator(initialValue: 1.0, trigger: taps) { content, scale in
                        content.scaleEffect(scale)
                    } keyframes: { _ in
                        SpringKeyframe(1.3, duration: 0.12)
                        SpringKeyframe(1.0, duration: 0.35, spring: .bouncy)
                    }
                Text(option.label)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
            .background(isCurrent ? Color.ink.opacity(0.18) : Color(.tertiarySystemFill), in: .rect(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.ink, lineWidth: 2).opacity(isCurrent ? 1 : 0)
            }
            .animation(AppModel.motion, value: isCurrent)
        }
        // A list row with several buttons needs .plain, or a tap anywhere fires all of them.
        .buttonStyle(.plain)
        .accessibilityLabel(option.label)
        .accessibilityHint("Shares this mood with your partner")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
