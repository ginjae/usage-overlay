import SwiftUI

@MainActor
final class GlassDamage: ObservableObject {
    nonisolated static let hitsToBreak = 3
    private static let recoveryDelay: TimeInterval = 1.5
    @Published private(set) var pattern: GlassFracture?
    @Published private(set) var reveal = 0.0
    @Published private(set) var isHealing = false
    private(set) var hits = 0
    private var lastPressTime: TimeInterval?
    private var pending: Task<Void, Never>?

    func strike(at point: CGPoint, pressedAt time: TimeInterval, size: CGSize, reduceMotion: Bool, capture: () -> CGImage?,
                shatter: (GlassFracture, CGImage?) -> Void) {
        guard hits < Self.hitsToBreak, size.width > 0, size.height > 0 else { return }
        if let lastPressTime {
            // A replayed mouse-down still belongs to the same physical click.
            guard time > lastPressTime else { return }
            if time - lastPressTime >= Self.recoveryDelay { hits = 0 }
        }
        lastPressTime = time
        pending?.cancel()
        if hits == 0 {
            var random = SystemRandomNumberGenerator()
            // A click during healing starts a new streak. Reuse the clean snapshot from before the cracks.
            let underlay = reduceMotion ? nil : (pattern?.underlay ?? capture())
            pattern = GlassFracture(size: size, impact: point, underlay: underlay, using: &random)
            guard pattern != nil else { return }
            isHealing = false
        }
        hits += 1
        if hits == Self.hitsToBreak, let pattern {
            shatter(pattern, reduceMotion ? nil : (capture() ?? pattern.underlay))
            return
        }

        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.065)) {
            reveal = Double(hits) / Double(Self.hitsToBreak - 1)
        }
        pending = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(Self.recoveryDelay))
                guard let self else { return }
                self.hits = 0
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.42)) { self.isHealing = true }
                try await Task.sleep(for: .milliseconds(420))
                self.reset()
            } catch { /* A new strike or hiding the panel cancelled recovery. */ }
        }
    }

    func reset() {
        pending?.cancel()
        pending = nil
        hits = 0
        lastPressTime = nil
        pattern = nil
        reveal = 0
        isHealing = false
    }
}

struct GlassBreakEffect: ViewModifier {
    @ObservedObject var damage: GlassDamage

    func body(content: Content) -> some View {
        content.overlay {
            if let pattern = damage.pattern {
                GlassDrawing(pattern: pattern, reveal: damage.reveal)
                    .opacity(damage.isHealing ? 0 : 1)
                    .id(ObjectIdentifier(pattern))
                    .transition(.identity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct GlassDrawing: View, Animatable {
    let pattern: GlassFracture
    var reveal: Double

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        Canvas { context, size in
            var glass = context
            glass.scaleBy(x: size.width / pattern.size.width, y: size.height / pattern.size.height)
            drawCracks(pattern, in: glass)
        }
    }

    private func drawCracks(_ pattern: GlassFracture, in context: GraphicsContext) {
        let frame = CGRect(origin: .zero, size: pattern.size)
        let image = pattern.underlay.map { context.resolve(Image(decorative: $0, scale: 1)) }
        for crack in pattern.cracks {
            let progress = crack.progress(at: reveal)
            guard progress > 0 else { continue }
            let visible = progress == 1 ? crack.line : crack.line.trimmedPath(from: 0, to: progress)
            if crack.kind == .hairline {
                let light = crack.glint
                context.stroke(visible, with: .linearGradient(
                    Gradient(colors: [.black.opacity(0.48 * light), .black.opacity(0.08)]),
                    startPoint: crack.start, endPoint: crack.end), lineWidth: 0.58)
                var rim = context
                rim.translateBy(x: crack.shift.width, y: crack.shift.height)
                rim.stroke(visible, with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.76 * light), .clear]),
                    startPoint: crack.start, endPoint: crack.end), lineWidth: 0.52)
                continue
            }
            let band = visible.strokedPath(StrokeStyle(lineWidth: 4.5, lineCap: .butt, lineJoin: .bevel))
            var edge = context
            edge.clip(to: band)
            if let image {
                var refraction = edge
                let width = hypot(crack.shift.width, crack.shift.height)
                refraction.clip(to: visible.strokedPath(StrokeStyle(lineWidth: 1.1 * width, lineCap: .butt, lineJoin: .bevel)))
                refraction.opacity = 0.46
                refraction.draw(image, in: frame.offsetBy(dx: crack.shift.width, dy: crack.shift.height))
            }
            let a = crack.start, b = crack.end
            let glint = crack.glint
            edge.fill(crack.lip, with: .linearGradient(
                Gradient(colors: [.black.opacity(0.55 * glint), .black.opacity(0.18), .black.opacity(0.32 * glint)]),
                startPoint: a, endPoint: b))
            edge.stroke(visible, with: .color(.black.opacity(0.30 * glint)), lineWidth: 0.45)
            edge.translateBy(x: -0.28 * crack.shift.width, y: -0.28 * crack.shift.height)
            edge.stroke(visible, with: .linearGradient(
                Gradient(stops: [.init(color: .white.opacity(0.80 * glint), location: 0),
                                 .init(color: .white.opacity(0.16), location: 0.40),
                                 .init(color: .white.opacity(0.76 * glint), location: 0.68),
                                 .init(color: .white.opacity(0.24), location: 1)]),
                startPoint: a, endPoint: b), lineWidth: 0.48)
        }
    }
}
