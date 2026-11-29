import Charts
import SwiftUI

struct WeeklyHistoryChart: View {
    let series: WeeklyHistory.Series
    let kind: PercentKind
    let resetsAt: Date?
    @ObservedObject private var settings = Settings.shared

    private var hasReadings: Bool { resetsAt == series.resetsAt && !series.samples.isEmpty }
    private let waitingMessage = "Waiting for this week’s first reading"

    var body: some View {
        GeometryReader { geometry in
            let end = resetsAt ?? series.resetsAt
            let start = end.addingTimeInterval(-7 * 86400)
            let days = resetsAt == nil ? [] : (0...7).map { start.addingTimeInterval(Double($0) * 86400) }
            let labels = labeledDays(width: geometry.size.width)
            let measure = kind == .remaining ? "Percent left" : "Percent used"
            let gradient = levelGradient
            let hasLine = hasReadings && series.samples.count > 1
            Chart {
                if hasLine {
                    ForEach(series.trendSamples, id: \.date) { sample in
                        LineMark(x: .value("Date", sample.date), y: .value(measure, kind.percent(used: sample.used)))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(gradient)
                            .alignsMarkStylesWithPlotArea()
                    }
                }
                if hasReadings, let latest = series.samples.last {
                    let color = settings.color(for: settings.level(remaining: 100 - latest.used)).color
                    PointMark(x: .value("Date", latest.date), y: .value(measure, kind.percent(used: latest.used)))
                        .symbolSize(hasLine ? 16 : 20)
                        .foregroundStyle(color.opacity(hasLine ? 0.5 : 1))
                }
            }
            .chartLegend(.hidden)
            .chartXScale(domain: start...end, range: .plotDimension(padding: 0))
            .chartYScale(domain: 0.0...100.0, range: .plotDimension(padding: 0))
            .chartXAxis {
                AxisMarks(position: .bottom, values: days) { tick in
                    AxisTick(length: 3).foregroundStyle(Color.secondary)
                    if labels.contains(tick.index), let date = tick.as(Date.self) {
                        let isInterior = tick.index > 0 && tick.index < 7
                        AxisValueLabel(centered: false, anchor: tick.index == 7 ? .topTrailing : .topLeading,
                                       collisionResolution: .disabled, horizontalSpacing: 0) {
                            Text(date, format: .dateTime.month(.defaultDigits).day())
                                .font(.system(size: 10, weight: .regular).monospacedDigit())
                                .foregroundStyle(Color.primary.opacity(0.62))
                                .visualEffect { label, bounds in
                                    label.offset(x: isInterior ? -bounds.size.width / 2 : 0)
                                }
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { tick in
                    if tick.as(Int.self) != 0 {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                            .foregroundStyle(Color.secondary.opacity(0.38))
                    }
                    AxisTick(length: 3).foregroundStyle(Color.secondary)
                    AxisValueLabel(centered: false) {
                        if let percent = tick.as(Int.self) {
                            Text(Double(percent) / 100, format: .percent.precision(.fractionLength(0)))
                                .font(.system(size: 10, weight: .regular).monospacedDigit())
                                .foregroundStyle(Color.primary.opacity(0.62))
                        }
                    }
                }
            }
            .chartPlotStyle { plot in
                plot.background {
                    GeometryReader { area in
                        Path { axes in
                            axes.move(to: .zero)
                            axes.addLine(to: CGPoint(x: 0, y: area.size.height))
                            axes.addLine(to: CGPoint(x: area.size.width, y: area.size.height))
                        }
                        .stroke(Color.secondary.opacity(0.8), lineWidth: 0.75)
                    }
                }
                .overlay {
                    if !hasReadings {
                        Text(waitingMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(height: 98)
        .padding(.top, 4)
        .accessibilityLabel("\(series.label) history")
        .accessibilityValue(hasReadings ? accessibleRange : waitingMessage)
    }

    private var levelGradient: LinearGradient {
        let limits = [0, settings.lowBelow, settings.midBelow, 100].map { min(100, max(0, $0)) }.sorted()
        var stops: [Gradient.Stop] = []
        for (lower, upper) in zip(limits, limits.dropFirst()) where lower < upper {
            let level = settings.level(remaining: (lower + upper) / 2)
            let color = settings.color(for: level).color
            // Hold the gauge color within each band and blend across its boundary.
            let inset = min(7, (upper - lower) / 2)
            stops.append(.init(color: color, location: (lower + inset) / 100))
            stops.append(.init(color: color, location: (upper - inset) / 100))
        }
        return LinearGradient(stops: stops, startPoint: kind == .remaining ? .bottom : .top,
                              endPoint: kind == .remaining ? .top : .bottom)
    }

    private func labeledDays(width: CGFloat) -> Set<Int> {
        switch width {
        case ..<255: return [0, 3, 7]
        case ..<365: return [0, 2, 4, 7]
        default: return [0, 1, 3, 5, 7]
        }
    }

    private var accessibleRange: String {
        guard let first = series.samples.first, let last = series.samples.last else { return "" }
        func point(_ sample: WeeklyHistory.Sample) -> String {
            let percent = Int(kind.percent(used: sample.used).rounded())
            return "\(percent)% \(kind.word) on \(sample.date.formatted(date: .abbreviated, time: .shortened))"
        }
        return first == last ? point(last) : "\(point(first)) to \(point(last))"
    }
}

extension WeeklyHistory.Series {
    /// Drop deviations of at most one percentage point before interpolating the display line.
    /// The original readings remain available for storage, the endpoint and accessibility.
    var trendSamples: [WeeklyHistory.Sample] {
        guard samples.count > 2 else { return samples }
        let last = samples.count - 1
        var keep = Set([0, last])
        var sections = [0...last]
        while let section = sections.popLast() {
            let left = section.lowerBound, right = section.upperBound
            let a = samples[left], b = samples[right]
            let duration = b.date.timeIntervalSince(a.date)
            guard right - left > 1, duration > 0 else { continue }
            var maxError = 1.0
            var corner: Int?
            for i in (left + 1)..<right {
                let fraction = samples[i].date.timeIntervalSince(a.date) / duration
                let error = abs(samples[i].used - (a.used + fraction * (b.used - a.used)))
                if error > maxError {
                    maxError = error
                    corner = i
                }
            }
            if let corner {
                keep.insert(corner)
                sections.append(left...corner)
                sections.append(corner...right)
            }
        }
        return keep.sorted().map { samples[$0] }
    }
}
