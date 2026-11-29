import AppKit
import SwiftUI
import XCTest
@testable import UsageOverlay

final class DetailsLayoutTests: XCTestCase {
    private var previousDomain: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        let defaults = Prefs.defaults
        previousDomain = defaults.volatileDomain(forName: "NSArgumentDomain")
        defaults.setVolatileDomain([
            "providers.claude": true,
            "details.claude": true, "details.codex": false,
            "details.claude.window": "all", "details.updated": true,
            "details.width": 300.0, "details.pace": false,
            "details.codexResets": false,
        ], forName: "NSArgumentDomain")
    }

    override func tearDown() {
        Prefs.defaults.setVolatileDomain(previousDomain, forName: "NSArgumentDomain")
        super.tearDown()
    }

    func testRecoveryFromWrappedErrorShrinksDetailsAndMenuWithoutReopening() throws {
        let now = Date()
        var note: String? = String(repeating: "A temporary error occurred. ", count: 12)
        let store = UsageStore(configuration: { .init(claude: true, codex: false, interval: 300) },
                               currentDate: { now }, readClaude: {
            ProviderUsage(name: "Claude", gauges: [Gauge(id: "session", label: "5-hour", percent: 20)],
                          updatedAt: now, note: note)
        })
        defer { store.stop() }
        store.start()
        finishRefresh(store)
        let item = DetailsMenuItem(store: store)
        let hosting = try XCTUnwrap(item.view)
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Refresh Now", action: nil, keyEquivalent: ""))
        menu.addItem(item)
        menu.addItem(.separator())
        hosting.layoutSubtreeIfNeeded()
        let tall = hosting.frame.height
        let tallMenu = menu.size.height

        note = nil
        store.refresh()
        finishRefresh(store)
        // Drive a rendering pass, without invoking menuWillOpen or manually resizing the view.
        hosting.layoutSubtreeIfNeeded()
        let fresh = NSHostingView(rootView: DetailsView(store: store))
        XCTAssertLessThan(hosting.frame.height, tall)
        XCTAssertEqual(hosting.frame.height, fresh.fittingSize.height, accuracy: 1)
        XCTAssertEqual(tallMenu - menu.size.height, tall - hosting.frame.height, accuracy: 1)
    }

    func testRefreshedWindowCountGrowsAndShrinksDetailsWithoutClipping() throws {
        let gauge = Gauge(id: "session", label: "5-hour", percent: 20)
        var gauges = [gauge]
        let store = UsageStore(configuration: { .init(claude: true, codex: false, interval: 300) },
                               readClaude: { ProviderUsage(name: "Claude", gauges: gauges) })
        defer { store.stop() }
        store.start()
        finishRefresh(store)
        let item = DetailsMenuItem(store: store)
        let hosting = try XCTUnwrap(item.view)
        hosting.layoutSubtreeIfNeeded()
        let short = hosting.frame.height

        gauges.append(Gauge(id: "week", label: "Weekly", percent: 40))
        store.refresh()
        finishRefresh(store)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hosting.frame.height, short)
        XCTAssertEqual(hosting.frame.height, ceil(hosting.fittingSize.height))

        gauges = [gauge]
        store.refresh()
        finishRefresh(store)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosting.frame.height, short)
    }

    func testSavedWeeklyChartAppearsAfterOneDayAndStaysAcrossAnOfflineReset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = WeeklyHistoryFile(url: directory.appendingPathComponent("history.json"))
        var now = Date()
        let reset = now.addingTimeInterval(2 * 86400)
        let gauge = Gauge(id: "week", label: "Weekly", percent: 24, resetsAt: reset, windowMinutes: 10080)
        let last = ProviderUsage(name: "Claude", gauges: [gauge], updatedAt: now)
        _ = try file.update(with: Snapshot(claude: last), now: now)
        let store = UsageStore(configuration: { .init(claude: true, codex: false, interval: 300) },
                               currentDate: { now }, historyFile: file,
                               readClaude: { ProviderUsage(name: "Claude", gauges: [], note: "Offline") })
        defer { store.stop() }
        store.start()
        finishRefresh(store)
        XCTAssertEqual(store.weeklyHistory.series.count, 1)

        let defaults = Prefs.defaults
        var options = defaults.volatileDomain(forName: "NSArgumentDomain")
        func height(showChart: Bool) throws -> CGFloat {
            options["details.weeklyHistory"] = showChart
            options["details.width"] = 240.0
            defaults.setVolatileDomain(options, forName: "NSArgumentDomain")
            let item = DetailsMenuItem(store: store)
            let hosting = try XCTUnwrap(item.view)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(hosting.frame.width, 240, accuracy: 1)
            return hosting.frame.height
        }
        XCTAssertEqual(try height(showChart: true), try height(showChart: false))
        now.addTimeInterval(86400)
        store.settingsChanged()
        finishRefresh(store)
        XCTAssertGreaterThan(try height(showChart: true), try height(showChart: false) + 36)
        now = reset
        store.settingsChanged()
        finishRefresh(store)
        XCTAssertGreaterThan(try height(showChart: true), try height(showChart: false) + 36)
    }

    private func finishRefresh(_ store: UsageStore) {
        let deadline = Date().addingTimeInterval(2)
        while store.isRefreshing && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(store.isRefreshing)
    }
}
