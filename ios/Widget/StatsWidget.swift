import WidgetKit
import SwiftUI

struct StatsEntry: TimelineEntry {
    let date: Date
    let today: Double?
    let yesterday: Double?
    let week: Double?
    let downloads7: Int?
    let currency: String
    let message: String?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> StatsEntry {
        StatsEntry(date: .now, today: 4.2, yesterday: 12.5, week: 80, downloads7: 950, currency: "USD", message: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (StatsEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        Task { completion(await load()) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<StatsEntry>) -> Void) {
        Task {
            let e = await load()
            completion(Timeline(entries: [e], policy: .after(.now.addingTimeInterval(3 * 3600))))
        }
    }
    private func load() async -> StatsEntry {
        guard let pass = Keychain.read() else {
            return StatsEntry(date: .now, today: nil, yesterday: nil, week: nil, downloads7: nil, currency: "USD", message: "Open the app to unlock")
        }
        do {
            let s = Summary(file: try await StatsLoader.fetch(passphrase: pass))
            return StatsEntry(date: .now, today: s.earnings(on: Summary.day(0)), yesterday: s.earnings(on: Summary.day(1)),
                              week: s.earnings(days: 7), downloads7: s.downloads("apple", days: 7) + s.downloads("play", days: 7),
                              currency: s.file.currency, message: nil)
        } catch {
            return StatsEntry(date: .now, today: nil, yesterday: nil, week: nil, downloads7: nil, currency: "USD", message: error.localizedDescription)
        }
    }
}

struct StatsWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: StatsEntry
    var body: some View {
        if let m = entry.message {
            Text(m).font(.caption).foregroundStyle(.secondary)
        } else if family == .systemSmall {
            VStack(alignment: .leading, spacing: 4) {
                Label("Today", systemImage: "dollarsign.circle.fill").font(.caption).foregroundStyle(.green)
                Text(Fmt.money(entry.today ?? 0, entry.currency)).font(.system(.title, design: .rounded).bold()).minimumScaleFactor(0.6)
                Text("Yesterday \(Fmt.money(entry.yesterday ?? 0, entry.currency))").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("7 days \(Fmt.money(entry.week ?? 0, entry.currency))").font(.caption2.bold())
            }
        } else {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Earnings today", systemImage: "dollarsign.circle.fill").font(.caption).foregroundStyle(.green)
                    Text(Fmt.money(entry.today ?? 0, entry.currency)).font(.system(.title, design: .rounded).bold())
                    Text("Yesterday \(Fmt.money(entry.yesterday ?? 0, entry.currency))").font(.caption).foregroundStyle(.secondary)
                    Text("7 days \(Fmt.money(entry.week ?? 0, entry.currency))").font(.caption.bold())
                }
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    Label("Downloads", systemImage: "arrow.down.circle.fill").font(.caption).foregroundStyle(.blue)
                    Text(Fmt.int(entry.downloads7 ?? 0)).font(.system(.title, design: .rounded).bold())
                    Text("last 7 days").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

@main
struct StatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StatsWidget", provider: Provider()) { entry in
            StatsWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("App Stats")
        .description("AdMob earnings and downloads.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
