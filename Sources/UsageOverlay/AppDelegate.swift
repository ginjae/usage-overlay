import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var panel: OverlayPanel!
    private let store = UsageStore(historyFile: .applicationSupport)
    private let updater = Updater()
    private let settings = Settings.shared
    private var cancellables = Set<AnyCancellable>()
    /// 메뉴 윗부분에 그리는 사용량.
    private lazy var details = DetailsMenuItem(store: store)
    private lazy var showOverlayItem = item("Show Overlay", #selector(toggleOverlay))
    private lazy var settingsWindow = SettingsWindowController(
        store: store, updater: updater,
        actions: SettingsActions(refresh: { [weak self] in self?.store.refresh() },
                                 checkForUpdates: { [weak self] in self?.checkForUpdates() },
                                 installUpdate: { [weak self] release in self?.install(release) },
                                 openReleaseNotes: { [weak self] in self?.openReleasesPage() },
                                 resetOverlayPosition: { [weak self] in self?.resetOverlayPosition() }))
    /// 내용이 달라졌을 때만 메뉴바 이미지와 툴팁을 교체한다.
    private var renderedParts: [MenuBarPart] = []
    private var renderedResetDot = false
    private var renderedTooltip: String?
    /// 바뀐 설정이 CLI 조회나 업데이트 검사에 닿을 때만 그쪽을 깨운다.
    private var configuration = UsageStore.Configuration.preferences
    private var autoUpdate = Settings.shared.autoUpdate

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.migrateOverlayToLiquidGlass()
        NSApp.mainMenu = makeMainMenu()

        panel = OverlayPanel(store: store)
        panel.apply(settings)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageOnly
        statusItem.menu = makeDetailsMenu()
        updateStatusItem()

        // 스냅샷과 분 단위 시계에 반응한다.
        // 남은 시간을 메뉴바에 띄운 경우 값이 그대로여도 카운트다운은 흘러야 한다.
        store.$snapshot.map { _ in () }
            .merge(with: store.$now.map { _ in () })
            .merge(with: store.codexResets.$notice.removeDuplicates().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.updateStatusItem() }
            .store(in: &cancellables)

        // objectWillChange 는 값이 바뀌기 직전에 울린다. 다음 차례로 미뤄 바뀐 값을 읽는다.
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.settingsChanged() }
            .store(in: &cancellables)

        observeWorkspaceActivity()
        store.start()

        updater.onCheckFinished = { [weak self] outcome, userInitiated in
            self?.checkFinished(outcome, userInitiated: userInitiated)
        }
        updater.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
        updater.stop()
    }

    private func observeWorkspaceActivity() {
        let center = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, Notification.Name, UsageStore.SuspensionReason)] = [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .systemSleep),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .displaySleep),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, .inactiveSession),
        ]
        for (sleep, wake, reason) in events {
            for (name, suspended) in [(sleep, true), (wake, false)] {
                center.publisher(for: name)
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.store.setSuspended(suspended, for: reason) }
                    .store(in: &cancellables)
            }
        }
    }

    /// 설정 창에서 무엇이든 바뀌면 불린다. 그리는 쪽은 모두 다시 그리고,
    /// 공급자나 조회 주기처럼 CLI 에 닿는 값이 바뀌었을 때만 조회 쪽을 깨운다.
    private func settingsChanged() {
        updateStatusItem(force: true)
        panel.apply(settings)
        let next = UsageStore.Configuration.preferences
        if next != configuration {
            configuration = next
            store.settingsChanged()
        }
        if settings.autoUpdate != autoUpdate {
            autoUpdate = settings.autoUpdate
            updater.settingsChanged()
        }
    }

    /// 메뉴바 그림과 툴팁을 현재 설정에 맞춰 다시 만든다.
    /// 글꼴 · 간격 · 색은 조각에 담기지 않으므로 설정이 바뀌었을 때는 조각이 같아도 다시 그린다.
    private func updateStatusItem(force: Bool = false) {
        guard let button = statusItem.button else { return }
        let parts = MenuBarText.parts(for: store.snapshot, now: store.now)
        let showsResetDot = settings.showsCodexResetStatus && store.codexResets.notice == .unread
        let notice = showsResetDot ? "New Codex reset announcement" : nil
        if force || parts != renderedParts || showsResetDot != renderedResetDot {
            renderedParts = parts
            renderedResetDot = showsResetDot
            button.image = StatusBarImage.make(parts, showsResetDot: showsResetDot)
            button.setAccessibilityHelp(notice)
        }
        let tooltip = settings.menuBarTooltip
            ? MenuBarText.tooltip(for: store.snapshot, now: store.now, notice: notice) : nil
        if tooltip != renderedTooltip {
            renderedTooltip = tooltip
            button.toolTip = tooltip
        }
    }

    // MARK: - 메뉴바 메뉴

    /// 메뉴바를 누르면 뜨는 메뉴. 새로고침 아래에 갱신 시각과 사용량, 나머지 메뉴 항목을 놓는다.
    /// 시스템 메뉴라서 메뉴바 항목 강조 · 재질 · 위치 · 닫히는 방식이 다른 메뉴바 메뉴와 같다.
    /// macOS 27 은 직접 띄운 창에는 메뉴바 항목을 강조해 주지 않는다.
    private func makeDetailsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(item("Refresh Now", #selector(refreshNow), key: "r"))
        menu.addItem(details)
        menu.addItem(.separator())
        menu.addItem(showOverlayItem)
        menu.addItem(item("Reset Overlay Position", #selector(resetOverlayPosition)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        let updates = item("Check for Updates…", #selector(checkForUpdatesFromMenu))
        // Liquid Glass 에서는 시스템이 Settings… 에 톱니를 붙인다. 바로 아래 항목도 기호를 달아 글자 줄을 맞춘다.
        if drawsLiquidGlass {
            updates.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            // macOS 27 은 앱이 단 그림을 기본으로 감춘다. 보이게 하는 속성은 27 SDK 에만 있어서,
            // 26 SDK 로 빌드해도 켜지도록 이름으로 넣는다. (1 = NSMenuItem.ImageVisibility.visible)
            if updates.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
                updates.setValue(1, forKey: "preferredImageVisibility")
            }
        }
        menu.addItem(updates)
        menu.addItem(.separator())
        menu.addItem(item("Quit Usage Overlay", #selector(quit), key: "q"))
        return menu
    }

    /// 첫 레이아웃이나 새로고침 직후 바로 열어도 현재 내용 크기로 시작한다.
    func menuWillOpen(_ menu: NSMenu) {
        store.codexResets.setDetailsMenuOpen(true)
        details.sizeToFit()
        showOverlayItem.state = settings.overlayVisible ? .on : .off
    }

    func menuDidClose(_ menu: NSMenu) {
        store.codexResets.setDetailsMenuOpen(false)
    }

    /// 설정 창을 띄우는 동안 보이는 메뉴. 평소엔 메뉴바 앱이라 안 보이지만,
    /// 이게 있어야 글상자에서 ⌘V 로 붙이고 ⌘W 로 창을 닫는다.
    private func makeMainMenu() -> NSMenu {
        let app = NSMenu(title: "Usage Overlay")
        app.addItem(item("Settings…", #selector(openSettings), key: ","))
        app.addItem(.separator())
        app.addItem(item("Quit Usage Overlay", #selector(quit), key: "q"))

        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))

        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)),
                                  keyEquivalent: "m"))
        NSApp.windowsMenu = window

        let main = NSMenu()
        for menu in [app, edit, window] {
            let holder = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
        }
        return main
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    // MARK: - 동작

    @objc private func refreshNow() { store.refresh() }

    @objc private func openSettings() { settingsWindow.show() }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleOverlay() { settings.overlayVisible.toggle() }

    @objc private func resetOverlayPosition() {
        panel.resetPosition()
        if !settings.overlayVisible { settings.overlayVisible = true }
    }

    // MARK: - 업데이트

    private func checkForUpdates() { updater.check(userInitiated: true) }

    /// 결과는 설정 창의 Updates 쪽이 그린다. 메뉴에서 부르면 그쪽을 펼쳐 놓고 묻는다.
    @objc private func checkForUpdatesFromMenu() {
        settingsWindow.show(.updates)
        checkForUpdates()
    }

    private func openReleasesPage() { NSWorkspace.shared.open(Updater.releasesPage) }

    /// 자동 검사는 새 버전을 찾았을 때만 말을 건다.
    /// 설정 창에서 부른 검사는 결과가 무엇이든 Updates 쪽에 바로 뜨므로 알림창을 따로 띄우지 않는다.
    private func checkFinished(_ outcome: Updater.Outcome, userInitiated: Bool) {
        guard !userInitiated, case .found(let release) = outcome else { return }
        offerUpdate(release)
    }

    private func offerUpdate(_ release: Release) {
        let current = updater.currentVersion?.description ?? "?"
        let alert = NSAlert()
        alert.messageText = "Usage Overlay \(release.version) is available."
        let notes = Self.summary(of: release.notes)
        alert.informativeText = "You have \(current). Updating replaces the app and reopens it."
            + (notes.isEmpty ? "" : "\n\n" + notes)
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        switch run(alert) {
        case .alertFirstButtonReturn:
            install(release)
        case .alertThirdButtonReturn:
            updater.skip(release)
        default:
            break
        }
    }

    private func install(_ release: Release) {
        // 성공하면 앱이 그대로 종료되고 새 번들로 다시 뜬다. 여기 돌아오는 건 실패했을 때뿐이다.
        updater.install(release) { [weak self] message in
            guard let self else { return }
            let failure = NSAlert()
            failure.messageText = "Couldn't install the update."
            failure.informativeText = message
            failure.addButton(withTitle: "Open Releases Page")
            failure.addButton(withTitle: "OK")
            if self.run(failure) == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
        }
    }

    /// 릴리스 노트는 길이가 정해져 있지 않다. 알림창이 화면을 다 덮지 않을 만큼만 싣는다.
    private static func summary(of notes: String) -> String {
        let limit = 600
        guard notes.count > limit else { return notes }
        return notes.prefix(limit).trimmingCharacters(in: .whitespacesAndNewlines) + "\u{2026}"
    }

    /// 메뉴바 앱이라 늘 다른 앱이 앞에 있다. 알림창을 앞으로 끌어와야 보인다.
    @discardableResult
    private func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
}
