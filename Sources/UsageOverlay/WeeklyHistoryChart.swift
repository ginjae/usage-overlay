import Charts
import SwiftUI

struct WeeklyHistoryChart: View {
    let series: WeeklyHistory.Series
    let kind: PercentKind
    let resetsAt: Date?
    @ObservedObject private var settings = Settings.shared

    private var hasReadings: Bool { resetsAt == series.resetsAt && !series.chartSamples.isEmpty }
    private let waitingMessage = "Waiting for this week’s first reading"
    private let axisFont = Font.system(size: 9, weight: .regular).monospacedDigit()

    var body: some View {
        GeometryReader { geometry in
            let staggerDates = geometry.size.width < 270
            let end = resetsAt ?? series.resetsAt
            let start = end.addingTimeInterval(-WeeklyHistory.duration)
            let measure = kind == .remaining ? "Percent left" : "Percent used"
            Chart {
                if hasReadings, let latest = series.chartSamples.last {
                    let trend = series.trendSamples
                    let stops = historyColorStops(trend)
                    let hasLine = trend.count > 1
                    // Draw the extension separately so it cannot change the measured curve.
                    if let first = trend.first, first.date > start, let color = stops.byDate.first?.color {
                        let level = kind.percent(used: first.used)
                        RectangleMark(xStart: .value("Date", start), xEnd: .value("Date", first.date),
                                      yStart: .value(measure, 0.0), yEnd: .value(measure, level))
                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.32), color.opacity(0.04)],
                                                            startPoint: .top, endPoint: .bottom))
                            .accessibilityHidden(true)
                        RuleMark(xStart: .value("Date", start), xEnd: .value("Date", first.date),
                                 y: .value(measure, level))
                            .lineStyle(StrokeStyle(lineWidth: 1.7, dash: [2, 1]))
                            .foregroundStyle(color)
                            .accessibilityHidden(true)
                    }
                    if hasLine {
                        // On a weekly axis a refill can span less than a pixel in time.
                        // Color the stroke by its height so steep changes still cross every level.
                        let stroke = LinearGradient(stops: stops.byRemaining,
                                                    startPoint: kind == .remaining ? .bottom : .top,
                                                    endPoint: kind == .remaining ? .top : .bottom)
                        // Use date-bounded gradients. The onscreen renderer can merge stops
                        // in a week-wide gradient and carry the pre-refill color past the jump.
                        Plot {
                            ForEach(stops.byDate.indices.dropLast(), id: \.self) { index in
                                let left = stops.byDate[index], right = stops.byDate[index + 1]
                                RectangleMark(xStart: .value("Date", left.date), xEnd: .value("Date", right.date))
                                    .foregroundStyle(LinearGradient(colors: [left.color, right.color],
                                                                    startPoint: .leading, endPoint: .trailing))
                            }
                        }
                        .mask {
                            ForEach(trend, id: \.date) { sample in
                                AreaMark(x: .value("Date", sample.date), y: .value(measure, kind.percent(used: sample.used)))
                                    .interpolationMethod(.monotone)
                                    .foregroundStyle(LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.04)],
                                                                    startPoint: .top, endPoint: .bottom))
                            }
                        }
                        .accessibilityHidden(true)
                        ForEach(trend, id: \.date) { sample in
                            LineMark(x: .value("Date", sample.date), y: .value(measure, kind.percent(used: sample.used)))
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                                .foregroundStyle(stroke)
                                .alignsMarkStylesWithPlotArea()
                        }
                    }
                    if let color = stops.byDate.last?.color {
                        PointMark(x: .value("Date", max(start, latest.date)), y: .value(measure, kind.percent(used: latest.used)))
                            .symbolSize(hasLine ? 16 : 20)
                            .foregroundStyle(color.opacity(hasLine ? 0.5 : 1))
                    }
                }
            }
            .chartLegend(.hidden)
            .chartXScale(domain: start...end, range: .plotDimension(padding: 0))
            .chartYScale(domain: 0.0...100.0, range: .plotDimension(padding: 0))
            .chartXAxis {
                if resetsAt != nil {
                    AxisMarks(preset: .aligned, position: .bottom,
                              values: .stride(by: .day, roundLowerBound: false, roundUpperBound: false, calendar: .current)) { tick in
                        // A short tick can fall entirely in a gap of the default date-axis dash pattern.
                        AxisTick(centered: false, length: 3, stroke: StrokeStyle(lineWidth: 0.75))
                            .foregroundStyle(Color.secondary)
                        if let date = tick.as(Date.self) {
                            AxisValueLabel(centered: false, anchor: .top,
                                           collisionResolution: .disabled, horizontalSpacing: 0) {
                                Text(date, format: .dateTime.month(.defaultDigits).day())
                                    .font(axisFont)
                                    .foregroundStyle(Color.primary.opacity(0.62))
                                    .padding(.top, staggerDates && !tick.index.isMultiple(of: 2) ? 12 : 0)
                                    .padding(.trailing, 4)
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
                    AxisTick(centered: false, length: 3, stroke: StrokeStyle(lineWidth: 0.75))
                        .foregroundStyle(Color.secondary)
                    AxisValueLabel(centered: false) {
                        if let percent = tick.as(Int.self) {
                            Text(Double(percent) / 100, format: .percent.precision(.fractionLength(0)))
                                .font(axisFont)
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

    private func historyColorStops(_ samples: [WeeklyHistory.Sample])
        -> (byRemaining: [Gradient.Stop], byDate: [(date: Date, color: Color)]) {
        let limits = [0, settings.lowBelow, settings.midBelow, 100].map { min(100, max(0, $0)) }.sorted()
        var anchors: [(remaining: CGFloat, color: NSColor)] = []
        for (lower, upper) in zip(limits, limits.dropFirst()) where lower < upper {
            let midpoint = (lower + upper) / 2
            let level = settings.level(remaining: midpoint)
            let color = settings.color(for: level).nsColor
            // A threshold is halfway between its two colors, so both bands blend throughout.
            if let previous = anchors.last?.color {
                let blend = previous.blended(withFraction: 0.5, of: color) ?? color
                anchors.append((lower / 100, blend))
            } else {
                anchors.append((0, color))
            }
            if upper == 100 {
                anchors.append((1, color))
            } else if lower > 0 {
                anchors.append((midpoint / 100, color))
            }
        }

        // Each column of the fill takes its color from the remaining quota at that time.
        let levels = anchors.map(\.remaining)
        let palette = NSGradient(colors: anchors.map(\.color), atLocations: levels, colorSpace: .sRGB)
        var stops: [(date: Date, color: Color)] = []
        func append(_ date: Date, _ remaining: Double) {
            let color = palette?.interpolatedColor(atLocation: remaining)
                ?? settings.color(for: settings.level(remaining: remaining * 100)).nsColor
            stops.append((date, Color(nsColor: color)))
        }
        for (a, b) in zip(samples, samples.dropFirst()) {
            let left = 1 - a.used / 100, right = 1 - b.used / 100
            append(a.date, left)
            let crossings = levels.filter { min(left, right) < $0 && $0 < max(left, right) }
            for value in (left < right ? crossings : crossings.reversed()) {
                let fraction = (value - left) / (right - left)
                append(a.date.addingTimeInterval(b.date.timeIntervalSince(a.date) * fraction), value)
            }
        }
        if let last = samples.last {
            append(last.date, 1 - last.used / 100)
        }
        return (anchors.map { .init(color: Color(nsColor: $0.color), location: $0.remaining) }, stops)
    }

    private var accessibleRange: String {
        let samples = series.chartSamples
        guard let first = samples.first, let last = samples.last else { return "" }
        func point(_ sample: WeeklyHistory.Sample) -> String {
            let percent = Int(kind.percent(used: sample.used).rounded())
            return "\(percent)% \(kind.word) on \(sample.date.formatted(date: .abbreviated, time: .shortened))"
        }
        return first == last ? point(last) : "\(point(first)) to \(point(last))"
    }
}

extension WeeklyHistory.Series {
    /// Drop deviations of at most one percentage point before interpolating the display line.
    var trendSamples: [WeeklyHistory.Sample] {
        var samples = chartSamples
        if let first = samples.first, first.date < startsAt {
            samples[samples.startIndex] = .init(date: startsAt, used: first.used)
        }
        guard samples.count > 2 else { return Array(samples) }
        let first = samples.startIndex, last = samples.endIndex - 1
        var keep = Set([first, last])
        var sections = [first...last]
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
