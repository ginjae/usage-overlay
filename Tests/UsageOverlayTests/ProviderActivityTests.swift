import Foundation
import XCTest
@testable import UsageOverlay

final class ProviderActivityTests: XCTestCase {
    private var previousDomain: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        // Volatile overrides are local to this test process; installed app preferences stay intact.
        previousDomain = Prefs.defaults.volatileDomain(forName: "NSArgumentDomain")
        configure()
    }

    override func tearDown() {
        Prefs.defaults.setVolatileDomain(previousDomain, forName: "NSArgumentDomain")
        super.tearDown()
    }

    private func configure(_ extra: [String: Any] = [:]) {
        let defaults: [String: Any] = [
            "providers.claude": true, "providers.codex": true,
            "menuBarClaude": false, "menuBarCodex": false,
            "menuBar.claude.window": "all", "menuBar.codex.window": "all",
            "details.claude": false, "details.codex": false,
            "details.codexResets": false,
            "overlayClaude": true, "overlayCodex": true, "overlayVisible": false,
            "refreshSeconds": 300,
        ]
        Prefs.defaults.setVolatileDomain(defaults.merging(extra) { _, new in new }, forName: "NSArgumentDomain")
    }

    func testHiddenOverlayDoesNotKeepUnusedProvidersActive() {
        XCTAssertFalse(Settings.shared.reads(.claude))
        XCTAssertFalse(Settings.shared.reads(.codex))
        configure(["overlayVisible": true, "overlayCodex": false])
        XCTAssertTrue(Settings.shared.reads(.claude))
        XCTAssertFalse(Settings.shared.reads(.codex))
        configure(["menuBarClaude": true, "details.codex": true])
        XCTAssertTrue(Settings.shared.reads(.claude))
        XCTAssertTrue(Settings.shared.reads(.codex))
    }

    func testCodexReadsTheAccountBalanceAndEarliestAvailableExpiry() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cli = folder.appendingPathComponent("codex")
        let script = #"""
        #!/bin/sh
        read -r init
        read -r ready
        read -r request
        case "$request" in
          *excludeResetCreditDetails*) credits='null' ;;
          *account/rateLimits/read*) credits='[{"status":"available","expiresAt":400},{"status":"redeemed","expiresAt":150},{"status":"available","expiresAt":200},{"status":"available","expiresAt":null}]' ;;
          *) exit 1 ;;
        esac
        echo '{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":30}},"rateLimitResetCredits":{"availableCount":3,"credits":'$credits'}}}'
        """#
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        configure(["path.codex": cli.path])
        let response = CodexReader.read(includeResetDetails: true)
        XCTAssertEqual(response.gauges.first?.percent, 30)
        let resets = try XCTUnwrap(response.bankedResets)
        let initial = resets.summary(at: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(initial.count, 3)
        XCTAssertEqual(initial.expiry, Date(timeIntervalSince1970: 200))
        XCTAssertTrue(initial.complete)
        let later = resets.summary(at: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(later.count, 2)
        XCTAssertEqual(later.expiry, Date(timeIntervalSince1970: 400))
        let countOnly = try XCTUnwrap(CodexReader.read(includeResetDetails: false).bankedResets)
        let summary = countOnly.summary(at: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(summary.count, 3)
        XCTAssertNil(summary.expiry)
        XCTAssertFalse(summary.complete)
    }

    func testCappedListDoesNotUndercountOrPromiseAnExactEarliestExpiry() throws {
        let data = Data(#"{"availableCount":5,"credits":[{"status":"available","expiresAt":150}]}"#.utf8)
        let resets = try JSONDecoder().decode(BankedResets.self, from: data)
        let summary = resets.summary(at: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(summary.count, 5)
        XCTAssertEqual(summary.expiry, Date(timeIntervalSince1970: 150))
        XCTAssertFalse(summary.complete)
    }

    func testGlobalSwitchesOverrideSurfaceVisibilityAndCodexStatus() {
        var preferences: [String: Any] = [
            "menuBarClaude": true, "menuBarCodex": true, "details.claude": true, "details.codex": true,
            "overlayVisible": true, "details.codexResets": true, "providers.codex": false,
        ]
        let snapshot = Snapshot(claude: ProviderUsage(name: "Claude", gauges: []),
                                codex: ProviderUsage(name: "Codex", gauges: []))
        let now = Date()

        configure(preferences)
        XCTAssertEqual(Settings.shared.enabledProviders, [.claude])
        XCTAssertTrue(UsageStore.Configuration.preferences.claude)
        XCTAssertFalse(UsageStore.Configuration.preferences.codex)
        XCTAssertFalse(UsageStore.Configuration.preferences.codexResets)
        XCTAssertEqual(MenuBarText.parts(for: snapshot, now: now).count, 1)
        XCTAssertFalse(MenuBarText.tooltip(for: snapshot, now: now)?.contains("Codex") == true)

        preferences["providers.claude"] = false
        configure(preferences)
        XCTAssertFalse(UsageStore.Configuration.preferences.hasSources)
        XCTAssertEqual(MenuBarText.parts(for: snapshot, now: now).map(\.text), ["Usage"])
        XCTAssertNil(MenuBarText.tooltip(for: snapshot, now: now))

        preferences["providers.codex"] = true
        configure(preferences)
        XCTAssertEqual(Settings.shared.enabledProviders, [.codex])
        XCTAssertFalse(UsageStore.Configuration.preferences.claude)
        XCTAssertTrue(UsageStore.Configuration.preferences.codex)
        XCTAssertTrue(UsageStore.Configuration.preferences.codexResets)
    }

    func testShowingOverlayStartsQueryAndHidingClearsIt() {
        let fetched = expectation(description: "Visible overlay queries Claude")
        fetched.assertForOverFulfill = true
        let store = UsageStore(readClaude: {
            fetched.fulfill()
            return ProviderUsage(name: "Claude", gauges: [], updatedAt: Date())
        }, readCodex: { _ in
            XCTFail("Hidden Codex must not start a query")
            return ProviderUsage(name: "Codex", gauges: [])
        })
        defer { store.stop() }
        store.start()
        XCTAssertFalse(store.isRefreshing)

        configure(["overlayVisible": true, "overlayCodex": false])
        store.settingsChanged()
        XCTAssertTrue(store.isRefreshing)
        wait(for: [fetched], timeout: 2)
        let deadline = Date().addingTimeInterval(2)
        while store.isRefreshing && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertNotNil(store.snapshot.claude)

        configure()
        store.settingsChanged()
        store.refresh()
        XCTAssertFalse(store.isRefreshing)
        XCTAssertNil(store.snapshot.claude)
    }

    func testRefreshResultDistinguishesNewResponsesFromCachedUsage() {
        let now = Date()
        let gauges = [Gauge(id: "session", label: "5-hour", percent: 20)]
        let claude = ProviderUsage(name: "Claude", gauges: gauges, updatedAt: now)
        let codex = ProviderUsage(name: "Codex", gauges: gauges, updatedAt: now)
        var response = claude
        let store = UsageStore(configuration: { .init(claude: true, codex: true, interval: 300) },
                               readClaude: { response }, readCodex: { _ in codex })
        defer { store.stop() }
        func finishRefresh() {
            let deadline = Date().addingTimeInterval(2)
            while store.isRefreshing && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertFalse(store.isRefreshing)
        }

        store.start()
        finishRefresh()
        let firstResult = store.lastRefreshResult
        XCTAssertEqual(firstResult?.providers, [.claude, .codex])

        response = ProviderUsage(name: "Claude", gauges: [], note: "Unavailable")
        store.refresh()
        finishRefresh()

        XCTAssertEqual(store.snapshot.claude?.gauges, gauges)
        XCTAssertEqual(store.snapshot.claude?.updatedAt, now)
        XCTAssertEqual(store.lastRefreshResult?.providers, [.codex])
        XCTAssertNotEqual(store.lastRefreshResult?.id, firstResult?.id)
    }
}
