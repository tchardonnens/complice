import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    let date: Date
    let poke: Poke?
    var newPhotos = 0
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, poke: Poke(from: "Partner", mood: "🥰", note: "", at: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(placeholder(in: context))
    }

    // shortcut: polls every 15 min (WidgetKit's budget), upgrade to APNs widget pushes for instant pokes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            async let poke = try? PokesAPI.partner()
            async let photos = try? PokesAPI.pendingPhotos()
            let entry = Entry(date: .now, poke: await poke ?? nil, newPhotos: await photos?.count ?? 0)
            completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(15 * 60))))
        }
    }
}

struct PokeView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if family == .accessoryCircular {
            Text(entry.newPhotos > 0 ? "📸" : entry.poke?.mood ?? "💌").font(.system(size: 32))
        } else if let poke = entry.poke {
            VStack(spacing: 2) {
                photoBadge
                Text(poke.mood).font(.system(size: 48))
                Text(poke.note.isEmpty ? moodLabel(poke.mood) : poke.note)
                    .font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(poke.from).font(.caption).foregroundStyle(.secondary)
                Text(poke.at, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            VStack {
                photoBadge
                Text("💌").font(.system(size: 48))
                Text("No poke yet").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension PokeView {
    @ViewBuilder var photoBadge: some View {
        if entry.newPhotos > 0 {
            Text(entry.newPhotos == 1 ? "📸 New photo" : "📸 \(entry.newPhotos) new photos")
                .font(.caption.bold()).foregroundStyle(.pink)
        }
    }
}

@main
struct CompliceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CompliceWidget", provider: Provider()) { entry in
            PokeView(entry: entry)
                .containerBackground(.pink.opacity(0.15), for: .widget)
        }
        .configurationDisplayName("Partner's mood")
        .description("Your partner's latest poke.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}
