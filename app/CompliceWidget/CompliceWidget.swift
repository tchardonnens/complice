import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    let date: Date
    let mood: Mood?
    var newPhotos = 0
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, mood: Mood(from: "Partner", mood: "🥰", note: "", at: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(placeholder(in: context))
    }

    // shortcut: polls every 15 min (WidgetKit's budget), upgrade to APNs widget pushes for instant moods.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            // Moods arrive end-to-end encrypted: decrypt what's waiting (same lock as the app).
            _ = try? await SecureChannel.receive()
            let mood = (try? SecureChannel.status())?.partnerMood
            let photos = try? await API.pendingPhotos()
            let entry = Entry(date: .now, mood: mood, newPhotos: photos?.count ?? 0)
            completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(15 * 60))))
        }
    }
}

struct MoodView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if family == .accessoryCircular {
            Text(entry.newPhotos > 0 ? "📸" : entry.mood?.mood ?? "💌").font(.system(size: 32))
                .accessibilityLabel(spoken)
        } else if let mood = entry.mood {
            VStack(spacing: 2) {
                photoBadge
                Text(mood.mood).font(.system(size: 48))
                Text(mood.note.isEmpty ? moodLabel(mood.mood) : mood.note)
                    .font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(mood.from).font(.caption).foregroundStyle(.secondary)
                Text(mood.at, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
        } else {
            VStack {
                photoBadge
                Text("💌").font(.system(size: 48))
                Text("No mood yet").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
        }
    }
}

extension MoodView {
    /// What VoiceOver reads: the mood in words rather than the emoji's own name, then the note.
    var spoken: String {
        var parts: [String] = []
        if entry.newPhotos > 0 { parts.append(entry.newPhotos == 1 ? "New photo" : "\(entry.newPhotos) new photos") }
        if let mood = entry.mood {
            let label = moodLabel(mood.mood)
            parts.append("\(mood.from)'s mood: \(label.isEmpty ? mood.mood : label)")
            if !mood.note.isEmpty { parts.append(mood.note) }
            parts.append(mood.at.formatted(.relative(presentation: .named)))
        } else {
            parts.append("No mood yet")
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder var photoBadge: some View {
        if entry.newPhotos > 0 {
            Text(entry.newPhotos == 1 ? "📸 New photo" : "📸 \(entry.newPhotos) new photos")
                .font(.caption.bold()).foregroundStyle(.ink)
        }
    }
}

@main
struct CompliceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CompliceWidget", provider: Provider()) { entry in
            MoodView(entry: entry)
                .containerBackground(Color.ink.opacity(0.08), for: .widget)
        }
        .configurationDisplayName("Partner's mood")
        .description("Your partner's latest mood.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}
