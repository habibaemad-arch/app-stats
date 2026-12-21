import SwiftUI
import Charts

enum Period: Int, CaseIterable, Identifiable {
    case week = 7, month = 30
    var id: Int { rawValue }
    var label: String { self == .week ? "7 days" : "30 days" }
}

struct DashboardView: View {
    @EnvironmentObject var model: StatsViewModel
    @State private var period: Period = .week

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let file = model.file {
                        content(Summary(file: file))
                    } else if let e = model.error {
                        ContentUnavailableView("No stats yet", systemImage: "exclamationmark.icloud", description: Text(e))
                            .padding(.top, 60)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("App Stats")
            .refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Refresh") { Task { await model.refresh() } }
                        Button("Change passphrase", role: .destructive) { model.forget() }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .task { if model.file == nil { await model.refresh() } }
        }
    }

    @ViewBuilder
    private func content(_ s: Summary) -> some View {
        let cur = s.file.currency
        Picker("Period", selection: $period) {
            ForEach(Period.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)

        // Earnings
        Card(title: "AdMob earnings", systemImage: "dollarsign.circle.fill", tint: .green) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.money(s.earnings(days: period.rawValue), cur)).font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Today \(Fmt.money(s.earnings(on: Summary.day(0)), cur))")
                    Text("Yesterday \(Fmt.money(s.earnings(on: Summary.day(1)), cur))")
                }.font(.footnote).foregroundStyle(.secondary)
            }
            Chart(s.daily(days: period.rawValue, { $0.src == "admob" ? $0.earnings : nil }, series: { _ in "Earnings" })) {
                BarMark(x: .value("Day", $0.day, unit: .day), y: .value("USD", $0.value))
                    .foregroundStyle(.green.gradient)
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 140)
            AppList(lines: s.perApp("admob", days: period.rawValue), value: { Fmt.money($0, cur) })
        }

        // All-time earnings per app
        Card(title: "Earnings by app, all time", systemImage: "trophy.circle.fill", tint: .green) {
            let all = s.file.totals?["admob"] ?? []
            if all.isEmpty {
                Text("Appears after the next update").font(.footnote).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Total").bold()
                    Spacer()
                    Text(Fmt.money(all.reduce(0) { $0 + $1.earnings }, cur)).monospacedDigit().bold()
                }
                .font(.headline)
                Divider()
                VStack(spacing: 8) {
                    ForEach(all) { t in
                        HStack {
                            Text(t.app).lineLimit(1)
                            Spacer()
                            Text("\(Fmt.int(t.impressions)) ads").font(.caption).foregroundStyle(.secondary)
                            Text(Fmt.money(t.earnings, cur)).monospacedDigit().bold()
                        }
                        .font(.subheadline)
                    }
                }
                Text("AdMob estimated earnings in this AdMob account. Earlier ad accounts aren't included.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }

        // Downloads
        Card(title: "New downloads", systemImage: "arrow.down.circle.fill", tint: .blue) {
            HStack {
                Metric(label: "App Store", value: Fmt.int(s.downloads("apple", days: period.rawValue)),
                       note: s.latestDay("apple", metric: \.downloads).map { "to \(Fmt.short($0))" })
                Spacer()
                Metric(label: "Google Play", value: Fmt.int(s.downloads("play", days: period.rawValue)),
                       note: s.latestDay("play", metric: \.downloads).map { "to \(Fmt.short($0))" })
            }
            Chart(s.daily(days: period.rawValue,
                          { $0.src == "admob" ? nil : $0.downloads.map(Double.init) },
                          series: { $0.src == "apple" ? "App Store" : "Google Play" })) {
                BarMark(x: .value("Day", $0.day, unit: .day), y: .value("Downloads", $0.value))
                    .foregroundStyle(by: .value("Store", $0.series))
            }
            .chartForegroundStyleScale(["App Store": Color.blue, "Google Play": Color.teal])
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 140)
        }

        // Active users
        Card(title: "Active users", systemImage: "person.2.circle.fill", tint: .orange) {
            HStack {
                let a = s.latestActive("apple"), p = s.latestActive("play")
                Metric(label: "iPhone (devices/day)", value: a.map { Fmt.int($0.value) } ?? "–",
                       note: a.map { Fmt.short($0.day) } ?? "starts in 1-2 days")
                Spacer()
                Metric(label: "Android (active installs)", value: p.map { Fmt.int($0.value) } ?? "–",
                       note: p.map { Fmt.short($0.day) })
            }
        }

        Card(title: "App Store apps", systemImage: "apple.logo", tint: .primary) {
            AppList(lines: s.perApp("apple", days: period.rawValue), value: { Fmt.int(Int($0)) }, secondaryLabel: "active")
        }
        Card(title: "Google Play apps", systemImage: "play.circle.fill", tint: .teal) {
            AppList(lines: s.perApp("play", days: period.rawValue), value: { Fmt.int(Int($0)) }, secondaryLabel: "active")
        }

        VStack(alignment: .leading, spacing: 4) {
            if let g = s.file.generatedDate {
                Text("Updated \(g.formatted(.relative(presentation: .named)))")
            }
            ForEach(s.file.errors.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                Text("⚠︎ \(k == "play" ? "Google Play" : k == "admob" ? "AdMob" : k.capitalized): \(v)").foregroundStyle(.orange)
            }
            ForEach(s.file.notes, id: \.self) { Text($0) }
            if let e = model.error { Text(e).foregroundStyle(.red) }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

struct Card<Content: View>: View {
    let title: String
    let systemImage: String
    let tint: Color
    @ViewBuilder var body_: () -> Content

    init(title: String, systemImage: String, tint: Color, @ViewBuilder _ body: @escaping () -> Content) {
        self.title = title; self.systemImage = systemImage; self.tint = tint; self.body_ = body
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage).font(.headline).foregroundStyle(tint)
            body_()
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct Metric: View {
    let label: String
    let value: String
    var note: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.title, design: .rounded).bold())
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

struct AppList: View {
    let lines: [Summary.AppLine]
    let value: (Double) -> String
    var secondaryLabel: String? = nil
    var body: some View {
        if lines.isEmpty {
            Text("No data yet").font(.footnote).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 8) {
                ForEach(lines) { l in
                    HStack {
                        Text(l.name).lineLimit(1)
                        Spacer()
                        if let s = l.secondary, let lab = secondaryLabel {
                            Text("\(Fmt.int(s)) \(lab)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(value(l.value)).monospacedDigit().bold()
                    }
                    .font(.subheadline)
                }
            }
        }
    }
}
