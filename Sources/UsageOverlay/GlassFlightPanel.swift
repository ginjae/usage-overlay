import AppKit
import QuartzCore
import SwiftUI

struct GlassFlightLayout {
    let frame: CGRect
    let source: CGRect
    let distance: CGFloat
    static let fadeDuration: TimeInterval = 0.36
    private static let motionDuration: TimeInterval = 2.0

    init(source: CGRect, screen: CGRect) {
        let diagonal = hypot(source.width, source.height)
        distance = min(285, max(95, diagonal * 0.72))
        // Allow for the furthest flying tip and the rotated shard, even across a display seam.
        let padding = distance * Self.motionProgress(after: Self.fadeDuration) + diagonal / 2
        let visible = source.insetBy(dx: -padding, dy: -padding)
        frame = visible.intersection(screen.union(source)).integral
        self.source = CGRect(x: source.minX - frame.minX, y: frame.maxY - source.maxY,
                             width: source.width, height: source.height)
    }

    static func motionProgress(after elapsed: TimeInterval) -> Double {
        let t = min(1, max(0, elapsed / motionDuration))
        return t * (1.35 - 0.35 * t)
    }

    static func opacity(after elapsed: TimeInterval) -> Double {
        let t = min(1, max(0, elapsed / fadeDuration))
        return (1 - t) * (1 - t)
    }
}

/// A temporary click-through window lets the original overlay keep its size and saved position.
final class GlassFlightPanel: NSPanel {
    private var completion: Task<Void, Never>?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(layout: GlassFlightLayout, pattern: GlassFracture, image: CGImage, owner: OverlayPanel,
         cornerRadius: CGFloat, finished: @escaping () -> Void) {
        super.init(contentRect: layout.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        alphaValue = owner.alphaValue
        level = owner.level
        collectionBehavior = owner.collectionBehavior
        // Build the masks before starting the clock so the first frame aligns with the overlay.
        let shards = pattern.shards
        let start = CACurrentMediaTime()
        let hosting = NSHostingView(rootView: TimelineView(.animation) { _ in
            let elapsed = CACurrentMediaTime() - start
            let motion = GlassFlightLayout.motionProgress(after: elapsed)
            let opacity = GlassFlightLayout.opacity(after: elapsed)
            Canvas { context, _ in
                var glass = context
                glass.translateBy(x: layout.source.minX, y: layout.source.minY)
                let scaleY = layout.source.height / pattern.size.height
                glass.scaleBy(x: layout.source.width / pattern.size.width, y: scaleY)
                let pane = CGRect(origin: .zero, size: pattern.size)
                let roundedPane = Path(roundedRect: pane, cornerRadius: cornerRadius / scaleY, style: .continuous)
                let texture = glass.resolve(Image(decorative: image, scale: 1))
                for shard in shards {
                    let c = shard.center
                    let travel = layout.distance * shard.reach * motion
                    let dx = travel * cos(shard.bearing) * pattern.size.width / layout.source.width
                    let dy = travel * sin(shard.bearing) / scaleY
                    var piece = glass
                    piece.opacity = opacity
                    piece.translateBy(x: c.x + dx, y: c.y + dy)
                    piece.rotate(by: .degrees(shard.spin * motion))
                    piece.scaleBy(x: 1 - motion * (0.13 + shard.light), y: 1 - 0.15 * motion)
                    piece.translateBy(x: -c.x, y: -c.y)
                    let face = Path(shard.face)
                    piece.clip(to: roundedPane)
                    piece.clip(to: face)
                    piece.draw(texture, in: pane)
                    piece.stroke(face, with: .color(.white.opacity(0.16 + sin(.pi * motion) * 0.38)), lineWidth: 0.8)
                }
            }
        })
        hosting.sizingOptions = []
        contentView = hosting
        setFrame(layout.frame, display: false)
        order(.above, relativeTo: owner.windowNumber)
        completion = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(max(0, start + GlassFlightLayout.fadeDuration - CACurrentMediaTime())))
                finished()
            } catch { /* Closing the flight cancels its completion. */ }
        }
    }

    override func close() {
        completion?.cancel()
        completion = nil
        alphaValue = 0
        super.close()
        contentView = nil
    }
}
