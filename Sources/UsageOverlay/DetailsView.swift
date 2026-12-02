import SwiftUI

/// 새로고침 메뉴 바로 아래에 갱신 시각과 메뉴바에 다 못 담는 값을 창마다 펼쳐 보여 준다.
/// 오버레이 · 설정 · 종료는 그 아래에 보통 메뉴 항목으로 붙는다.
struct DetailsView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings = Settings.shared

    private var providers: [Provider] {
        settings.enabledProviders.filter { settings[keyPath: $0.detailsShown] }
    }

    var body: some View {
        let showHistory = settings.detailsWeeklyHistory && store.weeklyHistory.showsCharts(at: store.now)
        VStack(alignment: .leading, spacing: 12) {
            if settings.detailsUpdated, !providers.isEmpty {
                Text(store.isRefreshing ? "Refreshing…"
                     : Format.freshness(of: providers.compactMap { $0.usage(in: store.snapshot) }, from: store.now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
            }
            ForEach(Array(providers.enumerated()), id: \.element) { index, provider in
                if index > 0 { Divider() }
                ProviderDetails(provider: provider, usage: provider.usage(in: store.snapshot), now: store.now,
                                history: showHistory ? store.weeklyHistory.series.filter {
                                    $0.provider == provider.name
                                } : [])
            }
            if providers.isEmpty {
                Text(settings.enabledProviders.isEmpty
                     ? "No providers enabled. Turn one on in Settings → General."
                     : "No providers shown. Turn one on in Settings → Details.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if settings.showsCodexResetStatus {
                Divider()
                CodexResetsDetails(feed: store.codexResets, now: store.now)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: settings.detailsWidth, alignment: .leading)
    }
}

private struct ProviderDetails: View {
    @ObservedObject var settings = Settings.shared
    let provider: Provider
    let usage: ProviderUsage?
    let now: Date
    let history: [WeeklyHistory.Series]

    var body: some View {
        let selection = settings[keyPath: provider.detailsWindow]
        let live = usage?.gauges ?? []
        // Keep the chart available if this refresh has yet to return its weekly gauge.
        let saved = history.compactMap { series -> Gauge? in
            guard !live.contains(where: { $0.id == series.id }) else { return nil }
            return Gauge(id: series.id, label: series.label, percent: series.samples.last?.used ?? 0,
                         resetsAt: series.resetsAt, windowMinutes: 10080)
        }
        let gauges = selection.pick(from: live + saved)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(nsImage: provider.icon)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .frame(width: 13, height: 13)
                    .foregroundStyle(settings[keyPath: provider.accent].color)
                Text(usage?.name ?? provider.name)
                    .font(.headline)
                Spacer(minLength: 4)
                if settings.detailsPlan, let plan = usage?.plan {
                    Text(plan)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            // 숫자가 남아 있어도 이번 조회가 실패했다면 그 까닭을 같이 보여 준다.
            if let note = usage?.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !gauges.isEmpty {
                ForEach(gauges) { gauge in
                    let cycle = history.first { gauge.windowMinutes == 10080 && $0.id == gauge.id }
                    if saved.contains(where: { $0.id == gauge.id }), let cycle {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(gauge.label) history").font(.subheadline.weight(.medium))
                            WeeklyHistoryChart(series: cycle, kind: settings.detailsValue, resetsAt: cycle.currentReset(for: gauge, at: now))
                        }
                    } else {
                        WindowDetails(gauge: gauge, now: now, history: cycle)
                    }
                }
            } else if usage?.note == nil {
                Text(selection.emptyMessage(for: usage))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if provider == .codex, settings.detailsAvailableResets {
                bankedResets
            }
        }
    }

    private var bankedResets: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Banked resets")
                .fixedSize()
            Spacer(minLength: 0)
            if let summary = usage?.bankedResets?.summary(at: now) {
                if let expiry = summary.expiry {
                    let date = expiry.formatted(.dateTime.month(.abbreviated).day())
                    let label = if summary.count == 1 {
                        "expires"
                    } else {
                        summary.complete ? "Earliest expiry:" : "Earliest known expiry:"
                    }
                    Text("\(summary.count) · \(label) \(date)")
                        .multilineTextAlignment(.trailing)
                        .help(expiry.formatted(date: .complete, time: .shortened))
                } else if summary.count > 0 {
                    Text("\(summary.count) · \(summary.complete ? "no expiry" : "expiry unavailable")")
                } else {
                    Text("0")
                }
            } else {
                Text(usage == nil ? "Loading…" : "Unavailable")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

private struct WindowDetails: View {
    @ObservedObject var settings = Settings.shared
    let gauge: Gauge
    let now: Date
    let history: WeeklyHistory.Series?

    var body: some View {
        let kind = settings.detailsValue
        let value = kind.percent(of: gauge)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(gauge.label)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Text("\(Int(value.rounded()))% \(kind.word)")
                    .font(.subheadline.monospacedDigit())
            }
            if settings.detailsBars {
                UsageBar(fraction: value / 100, color: settings.levelColor(of: gauge).color, height: 6)
                    .padding(.bottom, history == nil ? 0 : 2)
            }
            if let history {
                WeeklyHistoryChart(series: history, kind: kind, resetsAt: history.currentReset(for: gauge, at: now))
            }
            ForEach([resetLine, paceLine].compactMap { $0 }, id: \.self) { line in
                Text(line)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// "Resets in 2h 10m · 12/9 Wed 9:39 AM". 카운트다운과 시각 중 켠 것만 잇는다.
    private var resetLine: String? {
        guard let resetsAt = gauge.resetsAt else { return nil }
        let countdown = Format.remaining(until: resetsAt, from: now)
        if countdown == "soon" { return "Resetting now" }
        switch (settings.detailsCountdown, settings.detailsResetTime) {
        case (true, true): return "Resets in \(countdown) · \(Format.clock(resetsAt))"
        case (true, false): return "Resets in \(countdown)"
        case (false, true): return "Resets \(Format.clock(resetsAt))"
        case (false, false): return nil
        }
    }

    private var paceLine: String? {
        guard settings.detailsPace, let pace = gauge.pace(at: now) else { return nil }
        switch pace {
        case .runsOut(let date) where date <= now:
            return "Limit reached until reset"
        case .runsOut(let date):
            return "At this pace, runs out in \(Format.remaining(until: date, from: now))"
        case .lasts(let used):
            let kind = settings.detailsValue
            let shown = kind == .remaining ? 100 - used : used
            return "At this pace, about \(Int(shown.rounded()))% \(kind.word) at reset"
        }
    }
}
