import Combine
import Foundation
import OSLog

/// 주기적으로 두 CLI를 돌려 스냅샷을 갱신한다.
/// 한쪽이 실패하면 그쪽만 직전 값을 유지한다. 둘을 같이 비우면 화면이 통째로 깜빡인다.
final class UsageStore: ObservableObject {
    let codexResets: CodexResetsStore
    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var weeklyHistory = WeeklyHistory()
    /// 남은 시간과 갱신 시각은 분 단위로만 표시한다.
    @Published private(set) var now = Date()
    /// 조회 중임을 표시하고 중복 요청을 막는다.
    @Published private(set) var isRefreshing = false
    /// 스냅샷에 남겨 둔 이전 수치와 이번에 받아 온 수치를 구분한다.
    private(set) var lastRefreshResult: RefreshResult?

    struct RefreshResult {
        let id = UUID()
        let providers: Set<Provider>
    }

    struct Configuration: Equatable {
        var claude: Bool
        var codex: Bool
        var interval: TimeInterval
        var codexResets = false
        var weeklyHistory = true
        var includeResetDetails = true

        static var preferences: Self {
            let settings = Settings.shared
            // 갱신마다 CLI를 두 개 띄우고 서버에 물어본다. 너무 잦으면 얻는 것 없이 시끄럽다.
            return Self(claude: settings.reads(.claude), codex: settings.reads(.codex),
                        interval: TimeInterval(max(30, settings.refreshSeconds)),
                        codexResets: settings.showsCodexResetStatus, weeklyHistory: settings.detailsWeeklyHistory,
                        includeResetDetails: settings.detailsCodex && settings.detailsAvailableResets)
        }

        var hasProviders: Bool { claude || codex }
        var hasSources: Bool { hasProviders || codexResets }
    }

    enum SuspensionReason { case systemSleep, displaySleep, inactiveSession }

    private let configuration: () -> Configuration
    private let currentDate: () -> Date
    private let historyFile: WeeklyHistoryFile?
    private var historyEnabled = false
    private let readClaude: () -> ProviderUsage
    private let readCodex: (Bool) -> ProviderUsage
    private let queue = DispatchQueue(label: "usage-overlay.reader", qos: .utility)
    private var displayTimer: Timer?
    private var refreshTimer: Timer?
    private var lastRefresh: Date?
    private var requestedResetDetails = false
    private var isRunning = false
    private var suspensionReasons: Set<SuspensionReason> = []

    init(configuration: @escaping () -> Configuration = { .preferences },
         currentDate: @escaping () -> Date = Date.init,
         codexResets: CodexResetsStore = CodexResetsStore(),
         historyFile: WeeklyHistoryFile? = nil,
         readClaude: @escaping () -> ProviderUsage = ClaudeReader.read,
         readCodex: @escaping (Bool) -> ProviderUsage = CodexReader.read) {
        self.configuration = configuration
        self.currentDate = currentDate
        self.codexResets = codexResets
        self.historyFile = historyFile
        self.readClaude = readClaude
        self.readCodex = readCodex
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        settingsChanged()
    }

    func stop() {
        isRunning = false
        historyEnabled = false
        codexResets.setEnabled(false)
        invalidateTimers()
    }

    deinit {
        displayTimer?.invalidate()
        refreshTimer?.invalidate()
    }

    /// 화면과 시스템의 깨움 알림 순서가 달라도 모두 복귀한 뒤에만 재개한다.
    func setSuspended(_ suspended: Bool, for reason: SuspensionReason) {
        if suspended {
            guard suspensionReasons.insert(reason).inserted else { return }
        } else {
            guard suspensionReasons.remove(reason) != nil else { return }
        }
        settingsChanged()
    }

    func settingsChanged() {
        let config = configuration()
        if isRunning, historyEnabled != config.weeklyHistory {
            historyEnabled = config.weeklyHistory
            if historyEnabled { updateWeeklyHistory(with: Snapshot()) }
        }
        codexResets.setEnabled(isRunning && suspensionReasons.isEmpty && config.codexResets)
        if config.codexResets, codexResets.lastChecked == nil { codexResets.refresh() }
        var next = snapshot
        if !config.claude { next.claude = nil }
        if !config.codex { next.codex = nil }
        if next != snapshot { snapshot = next }

        guard isRunning, suspensionReasons.isEmpty, config.hasSources else {
            invalidateTimers()
            return
        }

        now = currentDate()
        if displayTimer == nil {
            let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.now = self.currentDate()
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            displayTimer = timer
        }

        let missingProvider = (config.claude && snapshot.claude == nil)
            || (config.codex && snapshot.codex == nil)
            || (config.codexResets && codexResets.lastChecked == nil)
        let isDue = lastRefresh.map { currentDate().timeIntervalSince($0) >= config.interval } ?? true
        let needsResetDetails = config.codex && config.includeResetDetails && !requestedResetDetails
        if !isRefreshing && (missingProvider || isDue || needsResetDetails) {
            refresh()
        } else {
            scheduleRefresh()
        }
    }

    private func invalidateTimers() {
        displayTimer?.invalidate()
        displayTimer = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    /// 조회 시각으로 예약한다. 1초씩 세지 않으므로 잠자기 이후에도 주기가 밀리지 않는다.
    private func scheduleRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        let config = configuration()
        guard isRunning, suspensionReasons.isEmpty, config.hasSources, !isRefreshing,
              let lastRefresh else { return }
        let delay = max(1, lastRefresh.addingTimeInterval(config.interval).timeIntervalSince(currentDate()))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.refresh() }
        timer.tolerance = min(5, config.interval * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func refresh() {
        // CLI 응답을 기다리느라 한 번의 갱신이 몇 초 걸린다.
        // 그 사이 타이머가 또 부르면 프로세스가 쌓이므로 진행 중이면 건너뛴다.
        guard isRunning, suspensionReasons.isEmpty, !isRefreshing else { return }
        let config = configuration()
        guard config.hasSources else { return }
        codexResets.refresh()
        refreshTimer?.invalidate()
        refreshTimer = nil
        lastRefresh = currentDate()
        now = currentDate()
        isRefreshing = true
        // 어느 화면에도 안 띄우는 공급자는 읽지 않는다. 설정은 메인에서 한 번만 본다.
        let wantClaude = config.claude
        let wantCodex = config.codex
        requestedResetDetails = wantCodex && config.includeResetDetails
        queue.async { [weak self] in
            guard let self else { return }
            // 둘 다 프로세스를 띄우고 기다리는 일이라 순서대로 하면 시간이 두 배가 된다.
            var claude: ProviderUsage?
            var codex: ProviderUsage?
            let group = DispatchGroup()
            if wantClaude {
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    claude = self.readClaude()
                    group.leave()
                }
            }
            if wantCodex {
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    codex = self.readCodex(config.includeResetDetails)
                    group.leave()
                }
            }
            group.wait()

            DispatchQueue.main.async {
                self.now = self.currentDate()
                var next = self.snapshot
                // 값을 못 받았으면(게이지가 빈 채로 돌아왔으면) 직전 숫자를 남기고 사유만 갈아 끼운다.
                // 끈 공급자는 비운다. 안 그러면 툴팁에 다시 켜기 전의 숫자가 계속 남는다.
                let current = self.configuration()
                next.claude = current.claude ? Self.merge(new: claude, old: next.claude) : nil
                next.codex = current.codex ? Self.merge(new: codex, old: next.codex) : nil
                if next != self.snapshot { self.snapshot = next }
                if self.isRunning, current.weeklyHistory {
                    // Only record gauges returned by this refresh. A failed read leaves old gauges in next.
                    let fresh = Snapshot(claude: claude?.gauges.isEmpty == false ? next.claude : nil,
                                         codex: codex?.gauges.isEmpty == false ? next.codex : nil)
                    self.updateWeeklyHistory(with: fresh)
                }
                var refreshed: Set<Provider> = []
                if current.claude, claude?.updatedAt != nil { refreshed.insert(.claude) }
                if current.codex, codex?.updatedAt != nil { refreshed.insert(.codex) }
                self.lastRefreshResult = RefreshResult(providers: refreshed)
                self.isRefreshing = false
                // 조회 도중 켠 공급자도 읽되, 일반 완료는 다음 주기까지 쉰다.
                let enabledResetDetails = current.codex && current.includeResetDetails && !config.includeResetDetails
                if (current.claude && !wantClaude) || (current.codex && !wantCodex) || enabledResetDetails {
                    self.settingsChanged()
                } else {
                    self.scheduleRefresh()
                }
            }
        }
    }

    private func updateWeeklyHistory(with fresh: Snapshot) {
        guard let historyFile else { return }
        let date = currentDate()
        queue.async { [weak self] in
            do {
                let history = try historyFile.update(with: fresh, now: date)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.historyEnabled, self.weeklyHistory != history else { return }
                    self.weeklyHistory = history
                }
            } catch {
                Logger(subsystem: "io.github.ginjae.usage-overlay", category: "WeeklyHistory")
                    .error("Could not update weekly history: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 이번 읽기가 부실하면 직전 값으로 메운다. 화면에서 숫자가 사라지는 것보다 낡은 숫자가 낫다.
    private static func merge(new: ProviderUsage?, old: ProviderUsage?) -> ProviderUsage? {
        guard let new else { return old }
        guard let old, !old.gauges.isEmpty else { return new }
        // 하나도 못 받았으면 직전 숫자를 통째로 남기고 사유만 갈아 끼운다.
        guard !new.gauges.isEmpty else {
            var kept = old
            kept.note = new.note
            kept.bankedResets = new.bankedResets
            return kept
        }
        // 사용량이 0%이고 리셋 시각이 없으면 아직 시작하지 않은 창이므로 빈 값을 유지한다.
        // 사용 중인 창의 시각만 파싱에 실패했다면, 아직 지나지 않은 직전 시각으로만 메운다.
        var merged = new
        merged.gauges = new.gauges.map { gauge in
            guard gauge.resetsAt == nil, gauge.percent > 0,
                  let updatedAt = new.updatedAt,
                  let previous = old.gauges.first(where: { $0.label == gauge.label })?.resetsAt,
                  previous > updatedAt
            else { return gauge }
            var filled = gauge
            filled.resetsAt = previous
            return filled
        }
        return merged
    }
}
