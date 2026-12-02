import AppKit
import ObjectiveC.runtime
import SwiftUI
import XCTest
@testable import UsageOverlay

final class OverlayAppearanceTests: XCTestCase {
    @MainActor
    func testLiquidGlassShardSnapshotPreservesForegroundContrast() throws {
        guard drawsLiquidGlass else { throw XCTSkip("Liquid Glass requires a macOS 26 SDK and runtime") }
        let defaults = Prefs.defaults
        let previous = defaults.volatileDomain(forName: "NSArgumentDomain")
        defer { defaults.setVolatileDomain(previous, forName: "NSArgumentDomain") }
        defaults.setVolatileDomain(["overlay.background": "liquidGlass", "overlay.header": true,
                                   "overlay.footer": false, "overlay.scale": 1.0, "overlay.width": 244.0,
                                   "providers.claude": true, "overlay.claude": true, "providers.codex": false],
                                  forName: "NSArgumentDomain")
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        defer { panel.close() }
        for dark in [true, false] {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: OverlayView(store: UsageStore()))
            panel.contentView = view
            panel.setContentSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)

            // Sample the provider name inside the pane, clear of the icon and glass rim.
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            var ink = 0
            for y in Int(10 * scale)..<Int(27 * scale) {
                for x in Int(26 * scale)..<Int(68 * scale) {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          pixel.alphaComponent > 0.75 else { continue }
                    if dark ? pixel.redComponent > 0.75 : pixel.redComponent < 0.25 { ink += 1 }
                }
            }
            XCTAssertGreaterThan(ink, 10, "Expected \(dark ? "light" : "dark") lettering in the shard texture")
        }
    }

    func testAppearanceSwitchesOnThePanelAndReturnsToSystem() {
        let defaults = Prefs.defaults
        let previous = defaults.volatileDomain(forName: "NSArgumentDomain")
        defer { defaults.setVolatileDomain(previous, forName: "NSArgumentDomain") }
        let panel = OverlayPanel(store: UsageStore())
        defer { panel.close() }
        let view = NSView()
        panel.contentView = view
        let inherited = view.effectiveAppearance.name
        let appAppearance = NSApp?.appearance

        for (choice, expected) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua), ("system", inherited)] {
            defaults.setVolatileDomain(["overlay.appearance": choice, "overlayVisible": false], forName: "NSArgumentDomain")
            panel.apply(Settings.shared)
            XCTAssertEqual(view.effectiveAppearance.name, expected)
            XCTAssertTrue(NSApp?.appearance === appAppearance)
        }
        XCTAssertNil(panel.appearance)
    }

    func testLiquidGlassKeepsActiveAppearanceWithoutTakingFocus() throws {
        guard drawsLiquidGlass else { throw XCTSkip("Liquid Glass requires a macOS 26 SDK and runtime") }
        let selector = NSSelectorFromString("_hasActiveAppearance")
        let systemMethod = try XCTUnwrap(class_getInstanceMethod(NSPanel.self, selector))
        typealias ActiveAppearance = @convention(c) (NSWindow, Selector) -> Bool
        let systemAppearance = unsafeBitCast(method_getImplementation(systemMethod), to: ActiveAppearance.self)
        let previous = Prefs.defaults.volatileDomain(forName: "NSArgumentDomain")
        defer { Prefs.defaults.setVolatileDomain(previous, forName: "NSArgumentDomain") }
        func configure(_ background: String) {
            Prefs.defaults.setVolatileDomain([
                "overlay.background": background, "overlayVisible": false,
                "overlay.locked": false, "clickThrough": false,
            ], forName: "NSArgumentDomain")
        }
        configure("liquidGlass")
        let previousKey = NSApp?.keyWindow
        let panel = OverlayPanel(store: UsageStore())
        defer { panel.close() }
        panel.apply(Settings.shared)
        let method = try XCTUnwrap(class_getInstanceMethod(OverlayPanel.self, selector))
        let appearance = unsafeBitCast(method_getImplementation(method), to: ActiveAppearance.self)

        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.isMainWindow)
        XCTAssertTrue(appearance(panel, selector), "Unfocused Liquid Glass must retain its native active appearance")
        XCTAssertTrue(NSApp?.keyWindow === previousKey)
        XCTAssertTrue(panel.canBecomeKey, "The refresh button must remain focusable")
        XCTAssertFalse(panel.ignoresMouseEvents)

        for background in ["regular", "solid"] {
            configure(background)
            panel.apply(Settings.shared)
            XCTAssertEqual(appearance(panel, selector), systemAppearance(panel, selector),
                           "Other backgrounds must retain AppKit's normal appearance behavior")
            XCTAssertFalse(panel.isKeyWindow)
        }
    }
}
