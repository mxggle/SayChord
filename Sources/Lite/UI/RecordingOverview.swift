import SwiftUI

struct RecordingSummary {
    struct Row: Identifiable {
        let title: String
        let count: Int
        let seconds: Double
        var id: String { title }

        init(_ title: String, days: [RecordingDay]) {
            self.title = title
            count = days.reduce(0) { $0 + $1.count }
            seconds = days.reduce(0) { $0 + $1.seconds }
        }
    }

    let total: Row
    let periods: [Row]
    let week: [Row]

    init(days: [RecordingDay], now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        func offset(_ n: Int) -> Date { calendar.date(byAdding: .day, value: -n, to: today) ?? today }
        let monthStart = offset(29), weekStart = offset(6)
        let recent = days.filter { $0.date >= monthStart && $0.date <= today }
        let daily = (0..<7).map { index in
            let date = offset(index)
            let label = index == 0 ? "今天" : index == 1 ? "昨天" : "\(calendar.component(.month, from: date)) 月 \(calendar.component(.day, from: date)) 日"
            return Row(label, days: recent.filter { $0.date == date })
        }
        total = Row("累计", days: days)
        periods = [daily[0], daily[1], Row("近 7 天", days: recent.filter { $0.date >= weekStart }), Row("近 30 天", days: recent)]
        week = daily
    }

    static func duration(_ seconds: Double) -> String {
        if seconds > 0 && seconds < 1 { return "不足 1 秒" }
        let n = Int(seconds.rounded())
        if n < 60 { return "\(n) 秒" }
        return n % 60 == 0 ? "\(n / 60) 分钟" : "\(n / 60) 分 \(n % 60) 秒"
    }
}

struct RecordingOverview: View {
    @ObservedObject var history: History
    @ObservedObject var sync: UsageSync
    @State private var days: [RecordingDay] = []
    @State private var daily = false

    var body: some View {
        ScrollView {
            if history.hasRecordingStats {
                content(RecordingSummary(days: days))
                    .padding(.horizontal, 24).padding(.vertical, 20)
            } else {
                ContentUnavailableView("暂时无法读取录音统计", systemImage: "chart.bar.xaxis")
            }
        }
        .onAppear { reload(); sync.refresh() }
        .onChange(of: history.revision) { reload() }
        .onChange(of: sync.snapshots) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload() }
        .task(id: sync.enabled) {
            while sync.enabled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if NSApp.isActive { sync.refresh() }
            }
        }
    }

    private func reload() {
        days = history.recordingDays(including: sync.snapshots)
    }

    private func content(_ summary: RecordingSummary) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                stat("累计录音时长", icon: "waveform", value: RecordingSummary.duration(summary.total.seconds))
                stat("累计录音次数", icon: "mic", value: "\(summary.total.count.formatted()) 次")
            }

            VStack(spacing: 12) {
                HStack {
                    Text("录音明细").font(.headline)
                    Spacer()
                    Picker("统计方式", selection: $daily) {
                        Text("按时段").tag(false)
                        Text("按天").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                VStack(spacing: 0) {
                    columns(daily ? "最近 7 天" : "时段", "录音时长", "录音次数", "平均每次")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ForEach(daily ? summary.week : summary.periods) { row in
                        Divider()
                        columns(row.title, RecordingSummary.duration(row.seconds), "\(row.count.formatted()) 次",
                                row.count == 0 ? "—" : RecordingSummary.duration(row.seconds / Double(row.count)))
                            .monospacedDigit().accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 16)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "icloud").font(.title2).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("iCloud 云盘同步").font(.headline)
                        Text(sync.status).foregroundStyle(.secondary).font(.subheadline)
                    }
                    Spacer()
                    if sync.enabled {
                        Button { sync.refresh() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).help("立即同步").accessibilityLabel("立即同步")
                    }
                    Toggle("iCloud 云盘同步", isOn: Binding(get: { sync.enabled }, set: sync.setEnabled))
                        .labelsHidden().toggleStyle(.switch).accessibilityLabel("iCloud 云盘同步")
                }
                Text("只同步每天的录音次数和时长，不含音频和文字。关闭后只显示本机统计，云端数据会保留。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stat(_ title: String, icon: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(Color.accentColor)
                Text(title).foregroundStyle(.secondary)
            }
            Text(value).font(.system(size: 29, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.58).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func columns(_ period: String, _ duration: String, _ count: String, _ average: String) -> some View {
        HStack(spacing: 6) {
            Text(period).frame(maxWidth: .infinity, alignment: .leading)
            Text(duration).frame(maxWidth: .infinity, alignment: .trailing)
            Text(count).frame(maxWidth: .infinity, alignment: .trailing)
            Text(average).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1).minimumScaleFactor(0.75).padding(.vertical, 12)
    }
}
