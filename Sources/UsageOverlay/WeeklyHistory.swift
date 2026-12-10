import Darwin
import Foundation

struct WeeklyHistory: Codable, Equatable {
    static let duration: TimeInterval = 7 * 86400
    private static let resetTolerance: TimeInterval = 60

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

        var startsAt: Date { resetsAt.addingTimeInterval(-WeeklyHistory.duration) }

        var chartSamples: ArraySlice<Sample> {
            let start = startsAt
            let visible = samples.drop(while: { $0.date < start })
            // Codex readings can arrive just before the start derived from its reset time.
            guard provider == Provider.codex.name, visible.first?.date != start,
                  let previous = samples[..<visible.startIndex].last,
                  start.timeIntervalSince(previous.date) <= WeeklyHistory.resetTolerance else { return visible }
            return samples[(visible.startIndex - 1)...]
        }

        func currentReset(for gauge: Gauge, at now: Date) -> Date? {
            let hasKnownReset = gauge.percent > 0 || (provider == Provider.claude.name && !samples.isEmpty)
            guard let reset = gauge.resetsAt ?? (hasKnownReset ? resetsAt : nil), reset > now else { return nil }
            return resetsAt > now && accepts(reset: reset, used: gauge.percent) ? resetsAt : reset
        }

        fileprivate func matchesReset(_ reset: Date) -> Bool {
            abs(resetsAt.timeIntervalSince(reset)) < WeeklyHistory.resetTolerance
        }

        fileprivate func accepts(reset: Date, used: Double) -> Bool {
            if matchesReset(reset) { return true }
            // A revised Claude window can still include the last reading.
            guard provider == Provider.claude.name, let last = samples.last else { return false }
            return used >= last.used && (0...WeeklyHistory.duration).contains(reset.timeIntervalSince(last.date))
        }
    }

    private(set) var series: [Series] = []
    private var waitingUntil: Date?
    // Keep displaced Claude cycles through their reset, in case the server returns to them.
    private var interruptedClaudeCycles: [Series]?

    func showsCharts(at now: Date) -> Bool {
        // Files written before the one-day delay already showed charts for these series.
        waitingUntil.map { now >= $0 } ?? !series.isEmpty
    }

    mutating func record(_ fresh: Snapshot, now: Date) {
        if let waitingUntil, now >= waitingUntil { self.waitingUntil = nil }
        // Keep Claude's readings until the next response can clarify a revised reset time.
        for index in series.indices where series[index].provider != Provider.claude.name && series[index].resetsAt <= now {
            series[index].samples.removeAll()
        }
        var interrupted = interruptedClaudeCycles?.filter { $0.resetsAt > now } ?? []
        for provider in Provider.allCases {
            guard let usage = provider.usage(in: fresh), let date = usage.updatedAt, date <= now else { continue }
            for gauge in usage.gauges where gauge.windowMinutes == 10080 {
                let index = series.firstIndex { $0.provider == provider.name && $0.id == gauge.id }
                let knownReset = index.map { series[$0].resetsAt }
                guard let reset = gauge.resetsAt ?? (gauge.percent > 0 ? knownReset : nil),
                      reset > now, reset.timeIntervalSince(date) <= Self.duration + Self.resetTolerance,
                      (0...100).contains(gauge.percent) else { continue }
                let sample = Sample(date: date, used: gauge.percent)
                if series.isEmpty {
                    waitingUntil = date.addingTimeInterval(24 * 3600)
                }
                let cycle = Series(provider: provider.name, id: gauge.id, label: gauge.label,
                                   resetsAt: reset, samples: [sample])
                guard let index, let latest = series[index].samples.last else {
                    if let index { series[index] = cycle } else { series.append(cycle) }
                    continue
                }
                guard date > latest.date else { continue }
                var current = series[index]
                if provider == .claude, !current.matchesReset(reset),
                   let retained = interrupted.firstIndex(where: { $0.id == gauge.id && $0.matchesReset(reset) }) {
                    if current.resetsAt > now { interrupted.append(current) }
                    current = interrupted.remove(at: retained)
                }
                if current.accepts(reset: reset, used: sample.used) {
                    current.resetsAt = reset
                    // Keep the start and the latest observation of a flat stretch.
                    let points = current.samples
                    if points.count >= 2, points.last?.used == sample.used, points[points.count - 2].used == sample.used {
                        current.samples.removeLast()
                    }
                    current.samples.append(sample)
                    series[index] = current
                } else {
                    if provider == .claude, current.resetsAt > now { interrupted.append(current) }
                    series[index] = cycle
                }
            }
        }
        interruptedClaudeCycles = interrupted.isEmpty ? nil : interrupted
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
