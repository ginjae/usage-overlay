import Darwin
import Foundation

struct WeeklyHistory: Codable, Equatable {
    struct Sample: Codable, Equatable {
        let date: Date
        let used: Double
    }

    struct Series: Codable, Equatable, Identifiable {
        let provider: String
        let id: String
        let label: String
        var resetsAt: Date
        var samples: [Sample]

        func currentReset(for gauge: Gauge, at now: Date) -> Date? {
            let reset = gauge.resetsAt ?? (gauge.percent > 0 ? resetsAt : nil)
            return reset.flatMap { $0 > now ? $0 : nil }
        }
    }

    private(set) var series: [Series] = []
    private var waitingUntil: Date?

    func showsCharts(at now: Date) -> Bool {
        // Files written before the one-day delay already showed charts for these series.
        waitingUntil.map { now >= $0 } ?? !series.isEmpty
    }

    mutating func record(_ fresh: Snapshot, now: Date) {
        if let waitingUntil, now >= waitingUntil { self.waitingUntil = nil }
        // Keep the window identity so its chart survives the gap between cycles.
        for index in series.indices where series[index].resetsAt <= now {
            series[index].samples.removeAll()
        }
        for provider in Provider.allCases {
            guard let usage = provider.usage(in: fresh), let date = usage.updatedAt, date <= now else { continue }
            for gauge in usage.gauges where gauge.windowMinutes == 10080 {
                let index = series.firstIndex { $0.provider == provider.name && $0.id == gauge.id }
                let knownReset = index.map { series[$0].resetsAt }
                guard let reset = gauge.resetsAt ?? (gauge.percent > 0 ? knownReset : nil),
                      reset > now, reset.timeIntervalSince(date) <= 7 * 86400 + 60,
                      (0...100).contains(gauge.percent) else { continue }
                let sample = Sample(date: date, used: gauge.percent)
                if series.isEmpty {
                    waitingUntil = date.addingTimeInterval(24 * 3600)
                }
                if let index, let last = series[index].samples.last {
                    guard date > last.date else { continue }
                    if abs(series[index].resetsAt.timeIntervalSince(reset)) < 60 {
                        series[index].resetsAt = reset
                        // Keep the start and the latest observation of a flat stretch.
                        let points = series[index].samples
                        if points.count >= 2, last.used == sample.used, points[points.count - 2].used == sample.used {
                            series[index].samples.removeLast()
                        }
                        series[index].samples.append(sample)
                        continue
                    }
                }
                let cycle = Series(provider: provider.name, id: gauge.id, label: gauge.label,
                                   resetsAt: reset, samples: [sample])
                if let index { series[index] = cycle } else { series.append(cycle) }
            }
        }
    }
}

/// Coordinate the full read/merge/write so two app copies can share the current week.
struct WeeklyHistoryFile {
    let url: URL

    static var applicationSupport: Self {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(url: directory.appendingPathComponent("Usage Overlay/weekly-history.json"))
    }

    func update(with fresh: Snapshot, now: Date) throws -> WeeklyHistory {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // An atomic write replaces the data file. Its parent directory remains a stable lock.
        let lock = open(directory.path, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_CLOEXEC)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        let previous: WeeklyHistory
        do { previous = try JSONDecoder().decode(WeeklyHistory.self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { previous = WeeklyHistory() }
        var history = previous
        history.record(fresh, now: now)
        if previous != history {
            try JSONEncoder().encode(history).write(to: url, options: .atomic)
        }
        return history
    }
}
