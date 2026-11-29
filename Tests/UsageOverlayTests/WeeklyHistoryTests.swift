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
        XCTAssertEqual(afterReset.series.first?.samples, [])
        let next = try file.update(with: Snapshot(claude: usage(2, at: unlock, reset: firstReset.addingTimeInterval(week))), now: unlock)
        XCTAssertEqual(next.series.first?.samples.map(\.used), [2])
        XCTAssertTrue(next.showsCharts(at: unlock))
        let reopened = try file.update(with: Snapshot(), now: unlock.addingTimeInterval(week))
        XCTAssertTrue(reopened.showsCharts(at: unlock))
        XCTAssertEqual(reopened.series.first?.samples, [])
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
        XCTAssertTrue(history.series.allSatisfy { $0.samples.isEmpty })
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
