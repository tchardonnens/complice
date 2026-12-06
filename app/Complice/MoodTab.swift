import SwiftUI

struct MoodTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("myMood", store: sharedDefaults) private var myMood = ""
    @State private var note = ""
    @State private var emoji = ""
    @State private var pickingEmoji = false
    @FocusState private var writingNote: Bool
    @ScaledMetric(relativeTo: .title) private var emojiFieldSize = 34

    private var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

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
                    HStack(alignment: .center, spacing: 12) {
                        // Tapping the circle opens the emoji keyboard; picking one moves on to the note.
                        EmojiField(emoji: $emoji, editing: $pickingEmoji, size: emojiFieldSize) {
                            pickingEmoji = false
                            writingNote = true
                        }
                        .frame(width: 56, height: 56)
                        .background(Color(.tertiarySystemFill), in: .circle)
                        .overlay {
                            if emoji.isEmpty {
                                Image("ph.smiley").resizable().frame(width: 28, height: 28)
                                    .foregroundStyle(.secondary)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay {
                            Circle().strokeBorder(Color.ink, lineWidth: 2).opacity(pickingEmoji ? 1 : 0)
                        }
                        .animation(AppModel.motion, value: pickingEmoji)
                        TextField("Add a note (optional)", text: $note, axis: .vertical)
                            .lineLimit(1...6)
                            .focused($writingNote)
                            .submitLabel(emoji.isEmpty ? .done : .send)
                            // A vertical field types a newline on Return: treat it as Send (or Done) instead.
                            .onChange(of: note) { _, typed in
                                guard typed.contains("\n") else { return }
                                note = typed.replacingOccurrences(of: "\n", with: "")
                                if emoji.isEmpty { writingNote = false } else { Task { await send(emoji) } }
                            }
                    }
                    .padding(.vertical, 4)
                    Button { Task { await send(emoji) } } label: {
                        Label(emoji.isEmpty ? "Pick an Emoji to Share" : "Share \(emoji)", image: "ph.paper-plane-tilt")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.ink)
                    .foregroundStyle(Color(.systemBackground)) // ink is white in dark mode
                    .disabled(emoji.isEmpty)
                    .listRowSeparator(.hidden)
                    .accessibilityHint(trimmedNote.isEmpty ? "Shares this emoji with your partner" : "Shares this emoji and your note with your partner")
                    // At the largest text sizes, fewer and wider tiles, so each mood's name still fits.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 150 : 76), spacing: 10)], spacing: 10) {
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
            .scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }.fontWeight(.semibold)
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
        let note = trimmedNote
        self.note = ""
        self.emoji = ""
        dismissKeyboard()
        await model.sendMood(emoji, note: note)
    }

    private func dismissKeyboard() {
        pickingEmoji = false
        writingNote = false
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
                    .lineLimit(3)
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
