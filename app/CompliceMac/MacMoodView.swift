import SwiftUI

/// How you both feel: the partner's mood large, and a grid to share yours with a note.
struct MacMoodView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("myMood", store: sharedDefaults) private var myMood = ""
    @State private var note = ""

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                PartnerMoodCard()
                VStack(alignment: .leading, spacing: 12) {
                    Text("How do you feel?").font(.title3.weight(.semibold))
                    TextField("Add a note (optional)", text: $note)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 420)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(moodOptions, id: \.emoji) { option in
                            MoodButton(emoji: option.emoji, label: option.label, selected: myMood == option.emoji) {
                                Task { await model.sendMood(option.emoji, note: note.trimmingCharacters(in: .whitespacesAndNewlines)) }
                            }
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle("Mood")
    }
}

private struct PartnerMoodCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 18) {
            Text(model.partner?.mood ?? "♡")
                .font(.system(size: 64))
                .contentTransition(.numericText())
                .animation(.spring(response: 0.4, dampingFraction: 0.6), value: model.partner?.mood)
            VStack(alignment: .leading, spacing: 4) {
                if let mood = model.partner {
                    Text("\(mood.from) feels \(moodLabel(mood.mood).lowercased())").font(.title2.weight(.semibold))
                    if !mood.note.isEmpty { Text("“\(mood.note)”").font(.title3).foregroundStyle(.secondary) }
                    Text(mood.at, format: .relative(presentation: .named)).font(.callout).foregroundStyle(.tertiary)
                } else {
                    Text("\(model.partnerName) hasn't shared a mood yet").font(.title2.weight(.semibold))
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 20))
    }
}

private struct MoodButton: View {
    let emoji: String
    let label: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Text(emoji).font(.system(size: 34))
                    .scaleEffect(selected ? 1.15 : hovering ? 1.08 : 1)
                Text(label).font(.callout).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(hovering ? 0.12 : 0.06), in: .rect(cornerRadius: 14))
            .overlay { if selected { RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor, lineWidth: 2) } }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.55), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The menu bar item: the partner's mood at a glance, and yours in a click.
struct MenuBarMood: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage("myMood", store: sharedDefaults) private var myMood = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let mood = model.partner {
                HStack(spacing: 10) {
                    Text(mood.mood).font(.system(size: 36))
                    VStack(alignment: .leading) {
                        Text("\(mood.from) feels \(moodLabel(mood.mood).lowercased())").font(.headline)
                        if !mood.note.isEmpty { Text(mood.note).foregroundStyle(.secondary) }
                    }
                }
            } else {
                Text("No mood from \(model.partnerName) yet").font(.headline)
            }
            Divider()
            Text("Share yours").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(36)), count: 6), spacing: 6) {
                ForEach(moodOptions, id: \.emoji) { option in
                    Button { Task { await model.sendMood(option.emoji, note: "") } } label: {
                        Text(option.emoji).font(.title2)
                            .frame(width: 34, height: 34)
                            .background(myMood == option.emoji ? Color.accentColor.opacity(0.25) : .clear, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help(option.label)
                }
            }
            Divider()
            Button("Open Complice") {
                openWindow(id: "main")
                NSApp.activate()
            }
            .buttonStyle(.link)
        }
        .padding(14)
        .frame(width: 270)
    }
}
