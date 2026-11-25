import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    let date: Date
    let poke: Poke?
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
            let poke = (try? await PokesAPI.partner()) ?? nil
            completion(Timeline(entries: [Entry(date: .now, poke: poke)], policy: .after(.now.addingTimeInterval(15 * 60))))
        }
    }
}

struct PokeView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if family == .accessoryCircular {
            Text(entry.poke?.mood ?? "💌").font(.system(size: 32))
        } else if let poke = entry.poke {
            VStack(spacing: 2) {
                Text(poke.mood).font(.system(size: 48))
                Text(poke.note.isEmpty ? moodLabel(poke.mood) : poke.note)
                    .font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(poke.from).font(.caption).foregroundStyle(.secondary)
                Text(poke.at, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            VStack {
                Text("💌").font(.system(size: 48))
                Text("No poke yet").font(.caption).foregroundStyle(.secondary)
            }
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
