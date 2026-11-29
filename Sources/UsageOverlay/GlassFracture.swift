import SwiftUI

final class GlassFracture {
    struct Crack {
        enum Kind { case spoke, bridge, hairline, split }
        let kind: Kind
        let control: CGPoint
        let start: CGPoint
        let end: CGPoint
        let line: Path
        let lip: Path
        let shift: CGSize
        let glint: CGFloat
        let birth: Double
        let finish: Double

        func progress(at hit: Double) -> Double {
            max(0, min(1, (hit - birth) / (finish - birth)))
        }

        init(_ kind: Kind, start: CGPoint, control: CGPoint, end: CGPoint, birth: Double, finish: Double,
             width: CGFloat, using random: inout some RandomNumberGenerator) {
            self.kind = kind
            self.control = control
            self.start = start
            self.end = end
            self.birth = birth
            self.finish = finish
            line = Path { p in
                p.move(to: start)
                p.addQuadCurve(to: end, control: control)
            }
            let angle = atan2(end.y - start.y, end.x - start.x)
            let signedWidth = Bool.random(using: &random) ? width : -width
            shift = CGSize(width: -sin(angle) * signedWidth, height: cos(angle) * signedWidth)
            glint = .random(in: 0.55...1, using: &random)
            let lipControl = CGPoint(x: control.x + shift.width * 2, y: control.y + shift.height * 2)
            lip = Path { p in
                p.move(to: start)
                p.addQuadCurve(to: end, control: control)
                p.addQuadCurve(to: start, control: lipControl)
                p.closeSubpath()
            }
        }
    }

    struct Shard {
        let face: CGPath
        let center: CGPoint
        let spin: Double
        let bearing: CGFloat
        let reach: CGFloat
        let light: CGFloat
    }

    let size: CGSize
    let impact: CGPoint
    let underlay: CGImage?
    let cracks: [Crack]
    let cuts: CGPath

    lazy var shards: [Shard] = {
        Self.plates(in: size, cutBy: cuts).compactMap { face in
            let bounds = face.boundingBoxOfPath
            guard bounds.width * bounds.height > 0.04 else { return nil }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let dx = center.x - impact.x, dy = center.y - impact.y
            let bearing = hypot(dx, dy) > 0.5 ? atan2(dy, dx) : CGFloat.random(in: 0..<(2 * .pi))
            return Shard(face: face, center: center, spin: .random(in: -48...48),
                         bearing: bearing + .random(in: -0.15...0.15), reach: .random(in: 0.52...1),
                         light: .random(in: 0.12...0.32))
        }
    }()

    init?(size: CGSize, impact: CGPoint, underlay: CGImage? = nil, using random: inout some RandomNumberGenerator) {
        guard size.width > 0, size.height > 0 else { return nil }
        self.size = size
        self.underlay = underlay
        self.impact = impact
        var geometry = PatternRandom(state: .random(in: .min ... .max, using: &random))
        let mesh = Mesh(size: size, impact: impact, random: &geometry)
        let seams = mesh.cracks(geometry: &geometry, timing: &random)
        let hairlines = Self.impactHairlines(on: seams, size: size, using: &random)
        let wedges = mesh.wedgeCuts(in: size, around: impact, using: &random)
        let combined = CGMutablePath()
        for seam in seams + wedges { combined.addPath(seam.line.cgPath) }
        let facets = Self.facetCuts(in: size, around: impact, boundaries: combined, using: &random)
        for facet in facets { combined.addPath(facet.line.cgPath) }
        cuts = combined
        cracks = seams + hairlines + wedges + facets
    }

    private static func plates(in size: CGSize, cutBy boundaries: CGPath) -> [CGPath] {
        let pane = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        let gaps = boundaries.copy(strokingWithWidth: 0.22, lineCap: .round, lineJoin: .round, miterLimit: 2)
        return pane.subtracting(gaps).componentsSeparated()
    }

    // Short surface marks belong to the first strike only. Preserve their random sampling order.
    private static func impactHairlines(on seams: [Crack], size: CGSize, using random: inout some RandomNumberGenerator) -> [Crack] {
        let frame = CGRect(origin: .zero, size: size)
        let goal = min(36, max(5, Int(frame.width * frame.height / 1450)))
        var lines: [Crack] = []
        for _ in 0..<10 {
            let parents = (seams + lines).filter { $0.finish < 0.46 }.shuffled(using: &random)
            for parent in parents {
                let chord = hypot(parent.end.x - parent.start.x, parent.end.y - parent.start.y)
                guard chord > 6 else { continue }
                let t = CGFloat.random(in: 0.10...0.88, using: &random), u = 1 - t
                let a = CGPoint(x: u * parent.start.x + t * parent.control.x, y: u * parent.start.y + t * parent.control.y)
                let b = CGPoint(x: u * parent.control.x + t * parent.end.x, y: u * parent.control.y + t * parent.end.y)
                let start = CGPoint(x: u * a.x + t * b.x, y: u * a.y + t * b.y)
                guard frame.contains(start), !lines.contains(where: { hypot($0.start.x - start.x, $0.start.y - start.y) < 3.5 }) else { continue }
                let heading = atan2(b.y - a.y, b.x - a.x)
                let side: CGFloat = Bool.random(using: &random) ? 1 : -1
                let angle = heading + side * .random(in: 0.34...1.20, using: &random)
                let reach = min(chord * 0.74, CGFloat.random(in: 7...23, using: &random))
                let end = CGPoint(x: start.x + reach * cos(angle), y: start.y + reach * sin(angle))
                guard frame.contains(end) else { continue }
                let bend = angle + side * 0.21
                let control = CGPoint(x: start.x + reach * 0.45 * cos(bend), y: start.y + reach * 0.45 * sin(bend))
                let birth = max(parent.finish, Double.random(in: 0.22...0.40, using: &random))
                lines.append(Crack(.hairline, start: start, control: control, end: end, birth: birth,
                                   finish: min(0.5, birth + 0.075), width: 0.30, using: &random))
                if lines.count == goal { return lines }
            }
        }
        return lines
    }

    // Cut diagonally across a selection of existing plates. Clipping the chord to a single
    // plate gives both ends a real junction and leaves the surrounding wedges intact.
    private static func facetCuts(in size: CGSize, around impact: CGPoint, boundaries: CGPath,
                                  using random: inout some RandomNumberGenerator) -> [Crack] {
        let span = hypot(size.width, size.height)
        let shortSide = min(size.width, size.height)
        let minimum = min(span * 0.042, shortSide * 0.32)
        let budget = min(44, max(8, Int(sqrt(size.width * size.height) / 5.5)))
        var result: [Crack] = []
        for plate in plates(in: size, cutBy: boundaries).shuffled(using: &random) {
            let box = plate.boundingBoxOfPath
            guard hypot(box.width, box.height) > 2 * minimum else { continue }
            let center = CGPoint(x: box.midX, y: box.midY)
            let radial = atan2(center.y - impact.y, center.x - impact.x)
            let normal = radial + CGFloat.random(in: -0.68...0.68, using: &random)
            let nx = cos(normal), ny = sin(normal)
            let breadth = abs(nx) * box.width + abs(ny) * box.height

            // A long plate can take two separated, parallel cuts without crossing itself.
            let offsets = breadth > span * 0.32
                ? [CGFloat.random(in: -0.28 ... -0.13, using: &random), CGFloat.random(in: 0.10...0.29, using: &random)]
                : [CGFloat.random(in: -0.12...0.12, using: &random)]
            for offset in offsets {
                let x = center.x + offset * breadth * nx, y = center.y + offset * breadth * ny
                let chord = CGMutablePath()
                chord.move(to: CGPoint(x: x + span * ny, y: y - span * nx))
                chord.addLine(to: CGPoint(x: x - span * ny, y: y + span * nx))
                guard let (a, b) = longestSegment(in: chord.lineIntersection(plate), minimum: minimum) else { continue }
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let birth = Double.random(in: 0.84...0.90, using: &random)
                result.append(Crack(.split, start: a, control: mid, end: b, birth: birth,
                                    finish: birth + 0.10, width: 0.68, using: &random))
                if result.count == budget { return result }
            }
        }
        return result
    }

    private static func longestSegment(in clippedLine: CGPath, minimum: CGFloat) -> (CGPoint, CGPoint)? {
        var start = CGPoint.zero
        var longest = minimum
        var ends: (CGPoint, CGPoint)?
        clippedLine.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint:
                start = element.points[0]
            case .addLineToPoint:
                let end = element.points[0]
                let length = hypot(end.x - start.x, end.y - start.y)
                if length >= longest {
                    longest = length
                    ends = (start, end)
                }
                start = end
            default:
                break
            }
        }
        return ends
    }

    // Geometry has its own random stream. Changes to glints or click timing
    // must never rearrange the outer cracks of an existing seeded pattern.
    private struct PatternRandom {
        var state: UInt32

        mutating func unit() -> CGFloat {
            state = 1664525 &* state &+ 1013904223
            return CGFloat(state) / 4294967296
        }
    }

    private struct Node {
        let point: CGPoint
        let bearing: CGFloat
    }

    private struct Mesh {
        let bands: [[Node?]]
        let scale: CGFloat

        init(size: CGSize, impact: CGPoint, random: inout PatternRandom) {
            let scale = 540 / max(size.width, size.height)
            let frame = CGRect(origin: .zero, size: size)
            self.scale = scale
            let count = 12 + Int(5 * random.unit())
            var rows: [[Node?]] = [(0..<count).map { i in
                Node(point: impact, bearing: 10 + 360 * CGFloat(i) / CGFloat(count + 1))
            }]
            var radius: CGFloat = 15
            while radius < 500 {
                let depth = CGFloat(rows.count)
                let row: [Node?] = rows[rows.count - 1].map { prior in
                    guard let prior, depth == 1 || frame.contains(prior.point) else { return nil }
                    let bearing = min(350, prior.bearing + (random.unit() - 0.5) * 92 / CGFloat(count))
                    let theta = (bearing + 45) * .pi / 180
                    let distance = sqrt(2) * radius * (1 + (random.unit() - 0.5) / depth) / scale
                    return Node(point: CGPoint(x: impact.x + distance * cos(theta), y: impact.y + distance * sin(theta)),
                                bearing: bearing)
                }
                rows.append(row)
                radius *= 1.08 + 1.5 * random.unit()
            }
            bands = rows
        }

        // Send one long cut to the rim through selected gaps in the original fan.
        // On a shallow pane a corner can be the only long direction inside a gap.
        func wedgeCuts(in size: CGSize, around impact: CGPoint, using random: inout some RandomNumberGenerator) -> [Crack] {
            let frame = CGRect(origin: .zero, size: size)
            let corners = [CGPoint.zero, CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: size.height),
                           CGPoint(x: size.width, y: size.height)]
            let turn = 2 * CGFloat.pi
            let cornerAngles = corners.map { atan2($0.y - impact.y, $0.x - impact.x) }
            let roots = bands[1]
            let minimum = max(size.width, size.height) * 0.19
            var result: [Crack] = []
            for i in roots.indices.shuffled(using: &random) {
                let j = (i + 1) % roots.count
                guard let left = roots[i], let right = roots[j] else { continue }
                let base = (left.bearing + 45) * .pi / 180
                let gap = (right.bearing - left.bearing + 360).truncatingRemainder(dividingBy: 360) * .pi / 180
                let angle = base + gap * CGFloat.random(in: 0.20...0.79, using: &random)
                let alternatives = cornerAngles.filter { angle in
                    let offset = (angle - base + 2 * turn).truncatingRemainder(dividingBy: turn)
                    return offset > 0.04 * gap && offset < 0.96 * gap
                }
                for heading in [angle] + alternatives {
                    let dx = cos(heading), dy = sin(heading)
                    let tx = dx == 0 ? CGFloat.infinity : (dx > 0 ? size.width - impact.x : -impact.x) / dx
                    let ty = dy == 0 ? CGFloat.infinity : (dy > 0 ? size.height - impact.y : -impact.y) / dy
                    let distance = min(tx, ty)
                    let end = CGPoint(x: min(size.width, max(0, impact.x + distance * dx)),
                                      y: min(size.height, max(0, impact.y + distance * dy)))
                    let side = Bool.random(using: &random) ? i : j
                    let anchors = bands.dropFirst().compactMap { $0[side]?.point }.filter {
                        frame.contains($0) && hypot($0.x - impact.x, $0.y - impact.y) < 0.30 * distance
                    }
                    let start = anchors.randomElement(using: &random) ?? impact
                    guard hypot(end.x - start.x, end.y - start.y) >= minimum else { continue }
                    let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                    let birth = Double.random(in: 0.50...0.61, using: &random)
                    result.append(Crack(.split, start: start, control: mid, end: end, birth: birth,
                                        finish: birth + 0.22, width: 0.93, using: &random))
                    break
                }
                if result.count == roots.count * 2 / 3 { break }
            }
            return result
        }

        func control(_ a: CGPoint, _ b: CGPoint, _ rng: inout PatternRandom) -> CGPoint {
            let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
            let t = 0.30 + 0.50 * rng.unit()
            let bend = 2.9 * (rng.unit() - 0.5) * (1 + log(max(0.001, length * scale))) / scale
            return CGPoint(x: a.x + t * dx + bend * dy / max(0.001, length),
                           y: a.y + t * dy - bend * dx / max(0.001, length))
        }

        func cracks(geometry: inout PatternRandom, timing: inout some RandomNumberGenerator) -> [Crack] {
            let count = bands[0].count
            // Every main spoke races outward on the first strike; joins and finer forks deepen the second.
            let spans = (0..<count).map { spoke in
                let start = spoke == 0 ? 0 : Double.random(in: 0.01...0.055, using: &timing)
                return (start: start, duration: Double.random(in: 0.15...0.32, using: &timing))
            }
            let tips = (0..<count).map { i in
                max(1, bands.lastIndex(where: { $0[i] != nil }) ?? 1)
            }
            func reached(_ depth: Int, _ i: Int) -> Double {
                spans[i].start + spans[i].duration * Double(depth) / Double(tips[i])
            }

            var result: [Crack] = []
            var hasLateBridge = false
            for depth in 1..<bands.count {
                let inner = bands[depth - 1], row = bands[depth]
                for i in row.indices {
                    guard let a = inner[i]?.point, let b = row[i]?.point else { continue }
                    let next = (i + 1) % count
                    let middle = control(a, b, &geometry)
                    result.append(Crack(.spoke, start: a, control: middle, end: b, birth: reached(depth - 1, i),
                                        finish: reached(depth, i), width: depth == 1 ? 1.15 : 0.86, using: &timing))
                    for diagonal in [false, true] {
                        let target = depth + (diagonal ? 1 : 0)
                        guard target < bands.count, geometry.unit() < (diagonal ? 0.13 : 0.52),
                              let c = bands[target][next]?.point else { continue }
                        // Consume the curvature samples for omitted inner links too.
                        let middle = control(b, c, &geometry)
                        guard diagonal || depth > 1 else { continue }
                        let sourceReady = reached(depth, i), targetReady = reached(target, next)
                        let early = hasLateBridge && Double.random(in: 0..<1, using: &timing) < 0.55
                        if !early { hasLateBridge = true }
                        let birth = max(sourceReady, early ? 0.24 : .random(in: 0.50...0.80, using: &timing))
                        let finish = min(1, max(targetReady, birth + .random(in: 0.06...0.12, using: &timing)))
                        result.append(Crack(.bridge, start: b, control: middle, end: c, birth: birth,
                                            finish: finish, width: 0.60, using: &timing))
                    }
                }
            }
            return result
        }
    }
}
