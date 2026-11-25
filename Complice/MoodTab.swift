import SwiftUI

struct MoodTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage("myMood", store: sharedDefaults) private var myMood = ""
    @State private var note = ""
    @State private var sending: String?

    var body: some View {
        NavigationStack {
            List {
                ConnectionNotice()

                Section {
                    if let partner = model.partner {
                        PartnerMood(mood: partner)
                    } else {
                        ContentUnavailableView(
                            "No Mood Yet",
                            systemImage: "heart",
                            description: Text("When your partner shares how they feel, it shows up here.")
                        )
                    }
                } header: {
                    Text(model.partner.map { "\($0.from)'s Mood" } ?? "Your Partner")
                }

                Section {
                    TextField("Add a note (optional)", text: $note, axis: .vertical)
                        .lineLimit(1...3)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
                        ForEach(moodOptions, id: \.emoji) { option in
                            MoodButton(option: option, isCurrent: option.emoji == myMood, isSending: sending == option.emoji) {
                                Task { await send(option.emoji) }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .disabled(sending != nil)
                } header: {
                    Text("How Are You Feeling?")
                } footer: {
                    Text("Tap a mood to share it. Your partner sees it here and on their widget.")
                }
            }
            .navigationTitle("Mood")
            .toolbar { SettingsButton() }
            .refreshable { await model.refresh() }
            .sensoryFeedback(.success, trigger: model.sentCount)
        }
    }

    private func send(_ emoji: String) async {
        sending = emoji
        defer { sending = nil }
        if await model.sendMood(emoji, note: note.trimmingCharacters(in: .whitespacesAndNewlines)) {
            note = ""
        }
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
                Text(moodLabel(mood.mood).isEmpty ? mood.mood : moodLabel(mood.mood))
                    .font(.title2.bold())
                if !mood.note.isEmpty {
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
    let isSending: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .title) private var emojiSize = 34

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Text(option.emoji).font(.system(size: emojiSize)).opacity(isSending ? 0.3 : 1)
                    if isSending { ProgressView() }
                }
                Text(option.label)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
            .background(isCurrent ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill), in: .rect(cornerRadius: 14))
            .overlay {
                if isCurrent { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 2) }
            }
        }
        // A list row with several buttons needs .plain, or a tap anywhere fires all of them.
        .buttonStyle(.plain)
        .accessibilityLabel(option.label)
        .accessibilityHint("Shares this mood with your partner")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
