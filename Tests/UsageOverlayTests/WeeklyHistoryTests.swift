import SwiftUI
import XCTest
@testable import UsageOverlay

final class WeeklyHistoryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let week: TimeInterval = 7 * 86400

    private func usage(_ used: Double, at date: Date, reset: Date?, id: String = "weekly") -> ProviderUsage {
        let gauge = Gauge(id: id, label: "Weekly", percent: used, resetsAt: reset, windowMinutes: 10080)
        return ProviderUsage(name: "Provider", gauges: [gauge], updatedAt: date)
    }

    func testFirstDaySpansRestartAndWeeklyReset() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = WeeklyHistoryFile(url: folder.appendingPathComponent("history.json"))
        let firstReset = start.addingTimeInterval(3600)
        let unlock = start.addingTimeInterval(86400)
        let noReadings = try file.update(with: Snapshot(), now: start)
        XCTAssertFalse(noReadings.showsCharts(at: unlock))
        let first = try file.update(with: Snapshot(claude: usage(93, at: start, reset: firstReset)), now: start)
        XCTAssertEqual(first.series.first?.samples.count, 1)
        let afterReset = try file.update(with: Snapshot(), now: firstReset)
        XCTAssertFalse(afterReset.showsCharts(at: unlock.addingTimeInterval(-1)))
        XCTAssertTrue(afterReset.showsCharts(at: unlock))
        XCTAssertEqual(afterReset.series.first?.samples.map(\.used), [93])
        let inactive = usage(0, at: firstReset, reset: nil).gauges[0]
        XCTAssertNil(afterReset.series.first?.currentReset(for: inactive, at: firstReset))
        let next = try file.update(with: Snapshot(claude: usage(2, at: unlock, reset: firstReset.addingTimeInterval(week))), now: unlock)
        XCTAssertEqual(next.series.first?.samples.map(\.used), [2])
        XCTAssertTrue(next.showsCharts(at: unlock))
        let reopened = try file.update(with: Snapshot(), now: unlock.addingTimeInterval(week))
        XCTAssertTrue(reopened.showsCharts(at: unlock))
        XCTAssertNil(reopened.series.first?.currentReset(for: inactive, at: unlock.addingTimeInterval(week)))
    }

    func testLegacyHistoryKeepsPreviouslyVisibleCharts() throws {
        let sample = WeeklyHistory.Sample(date: start, used: 23)
        let series = WeeklyHistory.Series(provider: "Claude", id: "weekly", label: "Weekly",
                                          resetsAt: start.addingTimeInterval(week), samples: [sample])
        let data = try JSONEncoder().encode(["series": [series]])
        let imported = try JSONDecoder().decode(WeeklyHistory.self, from: data)
        XCTAssertTrue(imported.showsCharts(at: start))
    }

    func testPlateauKeepsItsEndpointsAndResetStartsANewLine() throws {
        var history = WeeklyHistory()
        let reset = start.addingTimeInterval(week)
        for (i, value) in [12.0, 12, 12, 18].enumerated() {
            let date = start.addingTimeInterval(Double(i) * 60)
            history.record(Snapshot(claude: usage(value, at: date, reset: reset)), now: date)
        }
        let cycle = try XCTUnwrap(history.series.first)
        XCTAssertEqual(cycle.samples.map(\.used), [12, 12, 18])
        XCTAssertEqual(cycle.samples.map(\.date), [start, start.addingTimeInterval(120), start.addingTimeInterval(180)])
        history.record(Snapshot(claude: usage(42, at: start, reset: reset)), now: start.addingTimeInterval(190))
        XCTAssertEqual(history.series, [cycle])
        history.record(Snapshot(claude: usage(1, at: reset, reset: reset.addingTimeInterval(week))), now: reset)
        XCTAssertEqual(history.series.count, 1)
        XCTAssertEqual(history.series[0].samples.map(\.used), [1])
    }

    func testClaudeWeekSurvivesASessionResetAndAWeeklyResetTimeCorrection() throws {
        var history = WeeklyHistory()
        let reset = start.addingTimeInterval(week - 3600)
        let sessionReset = start.addingTimeInterval(3600)
        var before = usage(29, at: start, reset: reset)
        before.gauges.append(Gauge(id: "session", label: "5-hour", percent: 100,
                                   resetsAt: sessionReset, windowMinutes: 300))
        history.record(Snapshot(claude: before), now: start)

        let session = Gauge(id: "session", label: "5-hour", percent: 0, resetsAt: nil, windowMinutes: 300)
        let sessionOnly = ProviderUsage(name: "Claude", gauges: [session], updatedAt: sessionReset)
        history.record(Snapshot(claude: sessionOnly), now: sessionReset)
        XCTAssertEqual(history.series.first?.samples.map(\.used), [29])
        let incompleteWeek = usage(0, at: sessionReset, reset: nil)
        history.record(Snapshot(claude: incompleteWeek), now: sessionReset)
        XCTAssertEqual(history.series.first?.samples.map(\.used), [29])
        XCTAssertEqual(history.series.first?.currentReset(for: incompleteWeek.gauges[0], at: sessionReset), reset)

        let later = sessionReset.addingTimeInterval(60)
        let correctedReset = reset.addingTimeInterval(60)
        var after = usage(30, at: later, reset: correctedReset)
        after.gauges.append(session)
        let previous = try XCTUnwrap(history.series.first)
        XCTAssertEqual(previous.currentReset(for: after.gauges[0], at: later), reset)
        history.record(Snapshot(claude: after), now: later)
        let corrected = try XCTUnwrap(history.series.first)
        XCTAssertEqual(corrected.resetsAt, correctedReset)
        XCTAssertEqual(corrected.samples.map(\.used), [29, 30])
    }

    func testClaudeReturnsToItsRecordedWeekAfterMultipleTemporaryResetChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = WeeklyHistoryFile(url: folder.appendingPathComponent("history.json"))
        let reset = start.addingTimeInterval(week - 3600)
        _ = try file.update(with: Snapshot(claude: usage(29, at: start, reset: reset)), now: start)

        let later = start.addingTimeInterval(120)
        let other = usage(1, at: later, reset: later.addingTimeInterval(week))
        let shifted = try file.update(with: Snapshot(claude: other), now: later)
        XCTAssertEqual(shifted.series.first?.samples.map(\.used), [1])

        let shiftedAgain = later.addingTimeInterval(120)
        let another = usage(1, at: shiftedAgain, reset: shiftedAgain.addingTimeInterval(week))
        let secondShift = try file.update(with: Snapshot(claude: another), now: shiftedAgain)
        XCTAssertEqual(secondShift.series.first?.samples.map(\.date), [shiftedAgain])

        let returned = shiftedAgain.addingTimeInterval(120)
        let restored = try file.update(with: Snapshot(claude: usage(30, at: returned, reset: reset)), now: returned)
        XCTAssertEqual(restored.series.first?.resetsAt, reset)
        XCTAssertEqual(restored.series.first?.samples.map(\.used), [29, 30])
    }

    func testLaterClaudeResetKeepsReadingsOutsideTheRevisedChartRange() throws {
        var history = WeeklyHistory()
        let reset = start.addingTimeInterval(week)
        for (minutes, used) in [(0.0, 2.0), (10, 3), (20, 5)] {
            let date = start.addingTimeInterval(minutes * 60)
            history.record(Snapshot(claude: usage(used, at: date, reset: reset)), now: date)
        }
        let later = start.addingTimeInterval(30 * 60)
        let revisedReset = reset.addingTimeInterval(2 * 60)
        history.record(Snapshot(claude: usage(12, at: later, reset: revisedReset)), now: later)
        let series = try XCTUnwrap(history.series.first)
        XCTAssertEqual(series.samples.map(\.used), [2, 3, 5, 12])
        XCTAssertEqual(series.trendSamples.map(\.used), [3, 5, 12])
    }

    func testCodexReadingJustBeforeWeekStartRendersAtTheBoundary() throws {
        var history = WeeklyHistory()
        let reset = start.addingTimeInterval(week)
        let early = start.addingTimeInterval(-30)
        let later = start.addingTimeInterval(2 * 3600)
        history.record(Snapshot(codex: usage(0, at: early, reset: reset)), now: early)
        XCTAssertEqual(history.series.first?.trendSamples.map(\.date), [start])
        history.record(Snapshot(codex: usage(1, at: later, reset: reset)), now: later)

        let series = try XCTUnwrap(history.series.first)
        XCTAssertEqual(series.chartSamples.map(\.date), [early, later])
        XCTAssertEqual(series.trendSamples.map(\.date), [start, later])
        XCTAssertEqual(series.trendSamples.map(\.used), [0, 1])
        XCTAssertEqual(series.samples.map(\.date), [early, later])
    }

    func testDelayedFirstReadingKeepsTheUnobservedIntervalOutOfTheTrend() {
        let boundary = WeeklyHistory.Sample(date: start, used: 0)
        let first = WeeklyHistory.Sample(date: start.addingTimeInterval(3.5 * 3600), used: 0)
        let later = WeeklyHistory.Sample(date: first.date.addingTimeInterval(300), used: 1)
        for provider in ["Codex", "Claude"] {
            var series = WeeklyHistory.Series(provider: provider, id: "weekly", label: "Weekly",
                                              resetsAt: start.addingTimeInterval(week), samples: [first])
            XCTAssertEqual(series.trendSamples, [first])
            series.samples.append(later)
            XCTAssertEqual(series.trendSamples, [first, later])
            XCTAssertEqual(Array(series.chartSamples), [first, later])
            XCTAssertEqual(series.samples, [first, later])

            series.samples = [later]
            XCTAssertEqual(series.trendSamples, [later])
            let latest = WeeklyHistory.Sample(date: later.date.addingTimeInterval(3600), used: 2)
            series.samples.append(latest)
            XCTAssertEqual(series.trendSamples, [later, latest])
            XCTAssertEqual(series.samples, [later, latest])
            series.samples = [boundary, later]
            XCTAssertEqual(series.trendSamples, [boundary, later])
        }
    }

    func testCodexChartIgnoresOldReadingsAndDoesNotDuplicateTheWeekStart() {
        let later = WeeklyHistory.Sample(date: start.addingTimeInterval(300), used: 2)
        let older = WeeklyHistory.Sample(date: start.addingTimeInterval(-61), used: 50)
        let nearStart = WeeklyHistory.Sample(date: start.addingTimeInterval(-30), used: 0)
        let exact = WeeklyHistory.Sample(date: start, used: 1)
        var series = WeeklyHistory.Series(provider: "Codex", id: "weekly", label: "Weekly",
                                         resetsAt: start.addingTimeInterval(week), samples: [older, later])
        XCTAssertEqual(series.trendSamples, [later])
        series.samples = [nearStart, exact, later]
        XCTAssertEqual(series.trendSamples, [exact, later])
    }

    func testTrendRemovesSmallStepsButKeepsASpikeAndTheLatestReading() {
        let levels = [15.0, 15, 16, 16, 17, 17, 18, 18, 19, 19, 20, 65, 20]
        let samples = levels.enumerated().map { index, used in
            WeeklyHistory.Sample(date: start.addingTimeInterval(Double(index) * 300), used: used)
        }
        let series = WeeklyHistory.Series(provider: "Claude", id: "week", label: "Weekly",
                                          resetsAt: start.addingTimeInterval(week), samples: samples)
        XCTAssertEqual(series.trendSamples, [samples[0], samples[10], samples[11], samples[12]])
        XCTAssertEqual(series.samples, samples)
    }

    @MainActor
    func testNearVerticalRefillStrokeChangesColorInBothDisplayModes() throws {
        let defaults = Prefs.defaults
        let previous = defaults.volatileDomain(forName: "NSArgumentDomain")
        defer { defaults.setVolatileDomain(previous, forName: "NSArgumentDomain") }
        defaults.setVolatileDomain(["colors.low": "#FF0000FF", "colors.mid": "#FFFF00FF",
                                    "colors.high": "#00FF00FF", "colors.lowBelow": 35.0, "colors.midBelow": 65.0],
                                   forName: "NSArgumentDomain")
        let refill = start.addingTimeInterval(week / 2)
        let series = WeeklyHistory.Series(provider: "Claude", id: "weekly", label: "Weekly",
                                          resetsAt: start.addingTimeInterval(week),
                                          samples: [.init(date: refill, used: 99),
                                                    .init(date: refill.addingTimeInterval(3), used: 0)])
        for kind in [PercentKind.remaining, .used] {
            let chart = WeeklyHistoryChart(series: series, kind: kind, resetsAt: series.resetsAt)
                .frame(width: 272).background(Color.white).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: chart)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            if kind == .used {
                let fill = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: 70)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(fill.redComponent - fill.greenComponent, 0.1)
            }
            // Before the first reading, the dashed extension stays at 99% used.
            let prefix = (bitmap.pixelsWide / 4)..<(bitmap.pixelsWide / 2)
            var dashedColumns = Set<Int>(), dashedRows = Set<Int>()
            for x in prefix {
                for y in 0..<bitmap.pixelsHigh {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.redComponent - color.greenComponent > 0.5 else { continue }
                    dashedColumns.insert(x)
                    dashedRows.insert(y)
                }
            }
            XCTAssertGreaterThan(dashedColumns.count, prefix.count / 3, kind.word)
            XCTAssertLessThan(dashedColumns.count, prefix.count * 4 / 5, kind.word)
            XCTAssertLessThanOrEqual(dashedRows.count, 5, kind.word)
            XCTAssertTrue(dashedRows.allSatisfy { kind == .remaining ? $0 > 140 : $0 < 25 }, kind.word)

            var redRows = Set<Int>(), greenRows = Set<Int>()
            // The only colored mark near the center is the refill. Look across its width
            // to tolerate subpixel placement and count enough rows to exclude the endpoint dot.
            for y in 0..<bitmap.pixelsHigh {
                for x in (bitmap.pixelsWide / 2)..<(bitmap.pixelsWide * 2 / 3) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let difference = color.redComponent - color.greenComponent
                    if difference > 0.5 { redRows.insert(y) }
                    if difference < -0.5 { greenRows.insert(y) }
                }
            }
            XCTAssertGreaterThan(redRows.count, 8, kind.word)
            XCTAssertGreaterThan(greenRows.count, 8, kind.word)
            let upper = kind == .remaining ? greenRows : redRows
            let lower = kind == .remaining ? redRows : greenRows
            XCTAssertLessThan(try XCTUnwrap(upper.max()), try XCTUnwrap(lower.min()), kind.word)
        }
    }

    func testOnlyActiveWeeklyGaugesAreRecordedAndAnUnknownResetIsNotInvented() {
        var history = WeeklyHistory()
        let reset = start.addingTimeInterval(week)
        var response = usage(30, at: start, reset: reset)
        response.gauges += [Gauge(id: "model", label: "Fable", percent: 14, resetsAt: reset, windowMinutes: 10080),
                            Gauge(id: "5h", label: "5-hour", percent: 2, resetsAt: reset, windowMinutes: 300)]
        history.record(Snapshot(claude: response, codex: usage(55, at: start, reset: nil)), now: start)
        XCTAssertEqual(history.series.map(\.id).sorted(), ["model", "weekly"])
        let later = start.addingTimeInterval(60)
        history.record(Snapshot(claude: usage(35, at: later, reset: nil)), now: later)
        XCTAssertEqual(history.series.first { $0.id == "weekly" }?.samples.map(\.used), [30, 35])
        history.record(Snapshot(), now: reset)
        XCTAssertTrue(history.series.allSatisfy { $0.currentReset(for: response.gauges[0], at: reset) == nil })
    }

    func testTwoWritersCanShareOneFileAndReloadBothProviders() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = url.appendingPathComponent("history.json")
        let date = start
        let reading = usage(9, at: date, reset: date.addingTimeInterval(week))
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            let snapshot = index == 0 ? Snapshot(claude: reading) : Snapshot(codex: reading)
            do { _ = try WeeklyHistoryFile(url: file).update(with: snapshot, now: date) }
            catch { XCTFail("Concurrent writer failed: \(error)") }
        }
        let loaded = try WeeklyHistoryFile(url: file).update(with: Snapshot(), now: date)
        XCTAssertEqual(Set(loaded.series.map(\.provider)), ["Claude", "Codex"])
        XCTAssertTrue(loaded.series.allSatisfy { $0.samples.count == 1 })
    }

    func testRefreshSkipsFailedReadsAndStopsRecordingWhenDisabled() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = WeeklyHistoryFile(url: folder.appendingPathComponent("history.json"))
        var date = start
        let reset = start.addingTimeInterval(week)
        var enabled = true
        var response = usage(20, at: date, reset: reset)
        let store = UsageStore(configuration: { .init(claude: true, codex: false, interval: 300, weeklyHistory: enabled) },
                               currentDate: { date }, historyFile: file, readClaude: { response })
        defer { store.stop() }
        func waitUntil(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(3)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            XCTAssertTrue(condition())
        }
        store.start()
        waitUntil { store.weeklyHistory.series.first?.samples.count == 1 }
        response = ProviderUsage(name: "Claude", gauges: [], note: "Offline")
        date.addTimeInterval(60)
        store.refresh()
        waitUntil { !store.isRefreshing }
        enabled = false
        store.settingsChanged()
        date.addTimeInterval(60)
        response = usage(73, at: date, reset: reset)
        store.refresh()
        waitUntil { !store.isRefreshing }
        enabled = true
        store.settingsChanged()
        date.addTimeInterval(60)
        response = usage(80, at: date, reset: reset)
        store.refresh()
        waitUntil { store.weeklyHistory.series.first?.samples.last?.used == 80 }
        XCTAssertEqual(try file.update(with: Snapshot(), now: date).series.first?.samples.map(\.used), [20, 80])
    }
}
