import Foundation

/// One local recording ledger. Never write a total across multiple sources back to this file.
struct UsageSnapshot: Codable, Equatable, Sendable {
    struct Day: Codable, Equatable, Sendable {
        let day: Int
        let count: Int
        let seconds: Double

        // Leave room for long sessions crossing midnight, but keep corrupt counters
        // out of the overview's integer sums and duration conversions.
        fileprivate var validCounters: Bool {
            (1...1_000_000).contains(count) && seconds.isFinite && seconds > 0 && seconds <= 7 * 86_400
        }

        fileprivate func date(in calendar: Calendar) -> Date? {
            guard (19700101...99991231).contains(day) else { return nil }
            let parts = DateComponents(year: day / 10000, month: day / 100 % 100, day: day % 100)
            // Calendar.date(from:) can silently normalize an invalid day into the next month.
            guard let date = calendar.date(from: parts), calendar.date(date, matchesComponents: parts) else { return nil }
            return calendar.startOfDay(for: date)
        }
    }

    let version: Int
    let source: UUID
    let days: [Day]

    init(source: UUID, days: [Day]) {
        self.version = 1
        self.source = source
        self.days = days.sorted { $0.day < $1.day }
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 2 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .version) == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "Unsupported usage version")
        }
        let source = try values.decode(UUID.self, forKey: .source)
        let days = try values.decode([Day].self, forKey: .days)
        let calendar = Calendar(identifier: .gregorian)
        var seen = Set<Int>()
        for row in days {
            guard row.validCounters, seen.insert(row.day).inserted, row.date(in: calendar) != nil else {
                throw DecodingError.dataCorruptedError(forKey: .days, in: values, debugDescription: "Invalid or repeated usage day")
            }
        }
        self.init(source: source, days: days)
    }

    // Counts and durations only increase. Replaying older files or conflict copies is safe.
    private static func maxima(_ snapshots: [Self]) -> [Int: Day] {
        Dictionary(snapshots.lazy.flatMap(\.days).map { ($0.day, $0) }, uniquingKeysWith: { a, b in
            Day(day: a.day, count: max(a.count, b.count), seconds: max(a.seconds, b.seconds))
        })
    }

    func combining(_ other: Self) -> Self {
        guard source == other.source else { return self }
        return Self(source: source, days: Array(Self.maxima([self, other]).values))
    }

    static func totals(_ snapshots: [Self]) -> [RecordingDay] {
        let calendar = Calendar(identifier: .gregorian)
        var sums: [Int: (count: Int, seconds: Double)] = [:]
        let sources = Dictionary(grouping: snapshots, by: \.source)
        for source in sources.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            for row in maxima(sources[source] ?? []).values where row.validCounters {
                let prior = sums[row.day] ?? (0, 0)
                sums[row.day] = (prior.0 + row.count, prior.1 + row.seconds)
            }
        }
        return sums.compactMap { key, sum in
            let row = Day(day: key, count: sum.count, seconds: sum.seconds)
            guard let date = row.date(in: calendar) else { return nil }
            return RecordingDay(date: date, count: row.count, seconds: row.seconds)
        }.sorted { $0.date < $1.date }
    }
}
