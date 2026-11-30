import Combine
import XCTest
@testable import UsageOverlay

final class GlassFractureTests: XCTestCase {
    func testSeededOuterCurvesMatchThePreviousPattern() throws {
        var rng = SeededRandom(state: 35)
        let size = CGSize(width: 244, height: 156)
        let point = CGPoint(x: size.width * CGFloat.random(in: 0.26...0.74, using: &rng),
                            y: size.height * CGFloat.random(in: 0.28...0.72, using: &rng))
        let pattern = try XCTUnwrap(GlassFracture(size: size, impact: point, using: &rng))
        var curves: [[Int64]] = []
        var start = CGPoint.zero
        let originalFan = CGMutablePath()
        for crack in pattern.cracks where crack.kind == .spoke || crack.kind == .bridge {
            originalFan.addPath(crack.line.cgPath)
        }
        originalFan.applyWithBlock { pointer in
            let e = pointer.pointee
            if e.type == .moveToPoint { start = e.points[0] }
            if e.type == .addQuadCurveToPoint, hypot(start.x - pattern.impact.x, start.y - pattern.impact.y) > 32 * 244.0 / 540 {
                curves.append([start, e.points[0], e.points[1]].flatMap { p in
                    [Int64((p.x * 1000).rounded()), Int64((p.y * 1000).rounded())]
                })
            }
        }
        // Fingerprint the endpoints and controls beyond the edited core, at 0.001 pt.
        let fingerprint = curves.sorted { $0.lexicographicallyPrecedes($1) }.joined()
            .reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64(bitPattern: $1)) &* 1099511628211 }
        XCTAssertEqual(curves.count, 63)
        XCTAssertEqual(fingerprint, 0x775761a6d4deddf7)
    }

    func testFirstHitOpensEverySpokeAndSecondHitSplitsWedgesToTheRim() throws {
        for size in [CGSize(width: 244, height: 156), CGSize(width: 440, height: 30)] {
            for seed in 1...16 {
                var random = SeededRandom(state: UInt64(seed))
                let pattern = try XCTUnwrap(GlassFracture(size: size, impact: CGPoint(x: size.width * 0.27, y: size.height * 0.71), using: &random))
                let cracks = pattern.cracks
                let roots = cracks.filter { $0.kind == .spoke && $0.start == pattern.impact }
                XCTAssertGreaterThanOrEqual(roots.count, 12)
                let earlyRoots = roots.filter { $0.progress(at: 0.5) == 1 }
                XCTAssertEqual(earlyRoots.count, roots.count)
                XCTAssertTrue(cracks.allSatisfy { $0.progress(at: 0.5) == 0 || $0.progress(at: 0.5) == 1 })
                XCTAssertTrue(cracks.allSatisfy { $0.progress(at: 1) == 1 })
                let grown = cracks.filter { $0.kind != .hairline && $0.progress(at: 0.5) == 1 }
                let tips = Set(grown.map { NSStringFromPoint($0.end) })
                XCTAssertTrue(grown.allSatisfy { $0.start == pattern.impact || tips.contains(NSStringFromPoint($0.start)) })
                XCTAssertTrue(cracks.contains { $0.kind == .bridge && $0.birth >= 0.5 })
                let hairlines = cracks.filter { $0.kind == .hairline }
                XCTAssertGreaterThanOrEqual(hairlines.count, size.height > 30 ? 18 : 5)
                XCTAssertTrue(hairlines.allSatisfy { $0.finish <= 0.5 && $0.finish > $0.birth })

                let splits = cracks.filter { $0.kind == .split }
                XCTAssertTrue(splits.allSatisfy { $0.progress(at: 0.5) == 0 })
                let rimCuts = splits.filter { crack in
                    let p = crack.end
                    let edge = min(p.x, p.y, size.width - p.x, size.height - p.y)
                    return abs(edge) < 0.001 && hypot(p.x - crack.start.x, p.y - crack.start.y) >= size.width * 0.19
                }
                XCTAssertGreaterThanOrEqual(rimCuts.count, size.height > 30 ? 5 : 1)
                XCTAssertGreaterThan(splits.count, rimCuts.count)
                let firstEnds = Set(roots.map { NSStringFromPoint($0.end) })
                XCTAssertFalse(cracks.contains {
                    firstEnds.contains(NSStringFromPoint($0.start)) && firstEnds.contains(NSStringFromPoint($0.end))
                })
                XCTAssertGreaterThan(cracks.count, grown.count)
            }
        }
    }

    func testShardsCoverThePanelAndSeparateAlongItsCurves() throws {
        for size in [CGSize(width: 180, height: 30), CGSize(width: 244, height: 156), CGSize(width: 440, height: 250)] {
            var random = SeededRandom(state: 8)
            let points = [CGPoint(x: size.width / 2, y: size.height / 2), CGPoint(x: 1, y: size.height / 2),
                          CGPoint(x: size.width / 2, y: 1), CGPoint(x: size.width - 1, y: size.height / 2)]
            for point in points {
                let pattern = try XCTUnwrap(GlassFracture(size: size, impact: point, using: &random))
                XCTAssertEqual(pattern.impact, point)
                for shard in pattern.shards {
                    let dx = shard.center.x - point.x, dy = shard.center.y - point.y
                    if hypot(dx, dy) > 0.5 {
                        XCTAssertGreaterThan(dx * cos(shard.bearing) + dy * sin(shard.bearing), 0)
                    }
                }
                let faces = pattern.shards.map(\.face)
                XCTAssertGreaterThan(faces.count, 5)
                let cut = pattern.cuts.copy(strokingWithWidth: 0.45, lineCap: .round, lineJoin: .round, miterLimit: 2)
                var covered = 0
                for row in 0..<20 {
                    for col in 0..<40 {
                        let point = CGPoint(x: (CGFloat(col) + 0.5) * size.width / 40,
                                            y: (CGFloat(row) + 0.5) * size.height / 20)
                        let count = faces.filter { $0.contains(point) }.count
                        XCTAssertLessThanOrEqual(count, 1)
                        if count == 1 { covered += 1 } else { XCTAssertTrue(cut.contains(point)) }
                    }
                }
                XCTAssertGreaterThan(covered, 740)
            }
        }
    }

    @MainActor func testThirdClickBreaksAtTheFirstClickAndHealingAcceptsANewImpact() async {
        let damage = GlassDamage()
        let size = CGSize(width: 244, height: 156)
        let first = CGPoint(x: 29, y: 38), next = CGPoint(x: 195, y: 98)
        var completions = 0
        func strike(_ point: CGPoint) {
            damage.strike(at: point, pressedAt: ProcessInfo.processInfo.systemUptime, size: size, reduceMotion: true,
                          capture: { XCTFail("Reduced motion skips shard capture"); return nil },
                          shatter: { _, image in XCTAssertNil(image); completions += 1 })
        }
        strike(first)
        XCTAssertEqual(damage.reveal, 0.5)
        strike(next)
        XCTAssertEqual(damage.reveal, 1)
        XCTAssertEqual(damage.pattern?.impact, first)
        XCTAssertEqual(damage.hits, 2)
        let completedPattern = damage.pattern
        await waitFor(damage.$isHealing, matching: { $0 }, description: "Cracks start healing")
        XCTAssertEqual(completions, 0)
        XCTAssertEqual(damage.hits, 0)
        XCTAssertTrue(damage.isHealing)
        XCTAssertTrue(damage.pattern === completedPattern)
        XCTAssertEqual(damage.reveal, 1)
        strike(next)
        XCTAssertFalse(damage.isHealing)
        XCTAssertEqual(damage.reveal, 0.5)
        XCTAssertEqual(damage.pattern?.impact, next)
        strike(first)
        XCTAssertEqual(damage.pattern?.impact, next)
        XCTAssertEqual(completions, 0)
        strike(first)
        XCTAssertEqual(damage.hits, 3)
        XCTAssertEqual(completions, 1)
        strike(next)
        XCTAssertEqual(damage.hits, 3)
        damage.reset()
        strike(first)
        await waitFor(damage.$pattern, matching: { $0 == nil }, description: "Healed cracks disappear")
        XCTAssertNil(damage.pattern)
        XCTAssertEqual(completions, 1)
    }

    @MainActor func testRapidDoubleClickNeedsAThirdDistinctPressEvenWhenEventsAreReplayed() {
        let damage = GlassDamage()
        let size = CGSize(width: 244, height: 156)
        var shatters = 0
        func strike(_ time: TimeInterval, at x: CGFloat = 90) {
            damage.strike(at: CGPoint(x: x, y: 60), pressedAt: time, size: size, reduceMotion: true,
                          capture: { nil }, shatter: { _, _ in shatters += 1 })
        }
        strike(10, at: 15)
        // Both clicks may be dequeued before the previous streak's recovery task runs.
        strike(12)
        strike(12)
        strike(12.045)
        strike(12)
        strike(12.045)
        XCTAssertEqual(damage.pattern?.impact.x, 90)
        XCTAssertEqual(damage.hits, 2)
        XCTAssertEqual(damage.reveal, 1)
        XCTAssertEqual(shatters, 0)
        strike(12.09)
        XCTAssertEqual(shatters, 1)
        damage.reset()
    }

    func testShardWindowExtendsAroundThePaneAndFadesEarly() {
        for screen in [CGRect(x: 0, y: 0, width: 1440, height: 900),
                       CGRect(x: -1920, y: -320, width: 1920, height: 1080)] {
            let source = CGRect(x: screen.minX + 135, y: screen.maxY - 250, width: 244, height: 156)
            let layout = GlassFlightLayout(source: source, screen: screen)
            XCTAssertTrue(layout.frame.contains(source))
            XCTAssertGreaterThan(layout.frame.maxX, source.maxX)
            XCTAssertLessThan(layout.frame.minX, source.minX)
            XCTAssertGreaterThan(layout.frame.maxY, source.maxY)
            XCTAssertLessThan(layout.frame.minY, source.minY)
            XCTAssertEqual(layout.source.minX + layout.frame.minX, source.minX)
            XCTAssertEqual(layout.frame.maxY - layout.source.minY, source.maxY)
            XCTAssertGreaterThan(layout.distance, source.height / 2)
        }
        XCTAssertEqual(GlassFlightLayout.motionProgress(after: 0), 0)
        XCTAssertEqual(GlassFlightLayout.opacity(after: 0), 1)
        // At half the fade duration, shards have covered about 12% of their range.
        XCTAssertEqual(GlassFlightLayout.motionProgress(after: 0.18), 0.12, accuracy: 0.005)
        XCTAssertEqual(GlassFlightLayout.opacity(after: 0.18), 0.25, accuracy: 0.001)
        XCTAssertEqual(GlassFlightLayout.motionProgress(after: 0.36), 0.23, accuracy: 0.005)
        XCTAssertEqual(GlassFlightLayout.opacity(after: GlassFlightLayout.fadeDuration), 0)
        XCTAssertEqual(GlassFlightLayout.opacity(after: 1), 0)
    }

    @MainActor func testHidingThePanelClearsAnUnfinishedStreak() async {
        let damage = GlassDamage()
        let strike = {
            damage.strike(at: CGPoint(x: 20, y: 30), pressedAt: ProcessInfo.processInfo.systemUptime,
                          size: CGSize(width: 244, height: 156), reduceMotion: false,
                          capture: { nil }, shatter: { _, _ in XCTFail("Hiding cancels the old streak") })
        }
        strike()
        strike()
        damage.reset()
        strike()
        XCTAssertEqual(damage.hits, 1)
        await waitFor(damage.$pattern, matching: { $0 == nil }, description: "The new streak heals after hiding")
        XCTAssertNil(damage.pattern)
    }

    @MainActor private func waitFor<Value>(_ publisher: Published<Value>.Publisher,
                                            matching predicate: @escaping (Value) -> Bool, description: String) async {
        let change = expectation(description: description)
        let observation = publisher.first(where: predicate).sink { _ in change.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [change], timeout: 10)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        // SplitMix64 gives adjacent test seeds independent-looking first draws.
        state &+= 0x9e3779b97f4a7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return value ^ (value >> 31)
    }
}
