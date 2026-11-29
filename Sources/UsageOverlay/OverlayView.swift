import SwiftUI

struct OverlayView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings = Settings.shared

    private var providers: [Provider] {
        settings.enabledProviders.filter { settings[keyPath: $0.overlayShown] }
    }

    var body: some View {
        let scale = settings.overlayScale
        VStack(alignment: .leading, spacing: 11 * scale) {
            ForEach(providers, id: \.self) { provider in
                ProviderBlock(provider: provider, usage: provider.usage(in: store.snapshot))
            }
            // 둘 다 끄면 바닥글만 남아 빈 상자처럼 보인다. 고장이 아니라는 것만 알려 준다.
            if providers.isEmpty {
                Text("No providers shown")
                    .font(.system(size: 9.5 * scale))
                    .foregroundStyle(.secondary)
            }
            if settings.overlayFooter, !providers.isEmpty { footer }
        }
        .environment(\.now, store.now)
        .padding(.horizontal, 12 * scale)
        .padding(.vertical, 11 * scale)
        .frame(width: settings.overlayWidth, alignment: .leading)
        .modifier(Backdrop(background: settings.overlayBackground, shape: shape,
                           interactive: !settings.overlayClickThrough))
        .overlay {
            // Liquid Glass 의 반사선은 Backdrop 에서 그리므로 일반 테두리를 겹치지 않는다.
            if settings.overlayBorder && !settings.overlayBackground.usesLiquidGlass {
                shape.strokeBorder(Color.white.opacity(0.13), lineWidth: 1)
            }
        }
        .contentShape(shape)
        .opacity(settings.overlayOpacity)
        .modifier(WindowDrag(enabled: !settings.overlayLocked))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: settings.overlayCornerRadius, style: .continuous)
    }

    private var footer: some View {
        let scale = settings.overlayScale
        return HStack(spacing: 4) {
            Text(freshness)
                .font(.system(size: 9 * scale))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 4)
            OverlayRefreshButton(store: store, providers: providers, scale: scale)
        }
        .padding(.top, -2)
    }

    /// 값이 언제 것인지 늘 띄운다. 조용하면 멈춘 건지 최신인 건지 알 수 없다.
    private var freshness: String {
        Format.freshness(of: providers.compactMap { $0.usage(in: store.snapshot) }, from: store.now)
    }
}

private struct OverlayRefreshButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: UsageStore
    @State private var hovered = false
    @State private var confirmedRefresh: UUID?
    @State private var rotationStart: Date?
    let providers: [Provider]
    let scale: CGFloat

    var body: some View {
        Button(action: { store.refresh() }) {
            symbol
                .font(.system(size: 9 * scale, weight: .semibold))
                .frame(width: 14 * scale, height: 14 * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(OverlayRefreshButtonStyle(hovered: hovered && !store.isRefreshing && confirmedRefresh == nil,
                                              reduceMotion: reduceMotion))
        .disabled(store.isRefreshing)
        .onHover { hovered = $0 }
        .help(store.isRefreshing ? "Refreshing…" : "Refresh now")
        .accessibilityLabel("Refresh now")
        .accessibilityValue(status)
        .onChange(of: isSpinning, initial: true) {
            rotationStart = isSpinning ? Date() : nil
        }
        .onChange(of: store.lastRefreshResult?.id) {
            if let result = store.lastRefreshResult, providers.allSatisfy(result.providers.contains) {
                confirmedRefresh = result.id
            } else {
                confirmedRefresh = nil
            }
        }
        .task(id: confirmedRefresh) { [confirmedRefresh] in
            guard confirmedRefresh != nil else { return }
            do { try await Task.sleep(for: .milliseconds(800)) }
            catch { return }
            if !Task.isCancelled, self.confirmedRefresh == confirmedRefresh {
                self.confirmedRefresh = nil
            }
        }
    }

    private var status: String {
        if store.isRefreshing { return "Refreshing" }
        return confirmedRefresh == nil ? "" : "Refreshed"
    }

    private var isSpinning: Bool { store.isRefreshing && !reduceMotion }

    private var symbolName: String {
        if store.isRefreshing { return reduceMotion ? "hourglass" : "arrow.clockwise" }
        return confirmedRefresh == nil ? "arrow.clockwise" : "checkmark"
    }

    private var symbol: some View {
        // 대기할 때와 조회할 때 같은 아이콘을 쓰고, 조회하는 동안에만 회전 각도를 갱신한다.
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !isSpinning || rotationStart == nil)) { context in
            Image(systemName: symbolName)
                .rotationEffect(rotation(at: context.date))
        }
    }

    private func rotation(at date: Date) -> Angle {
        guard isSpinning, let rotationStart else { return .zero }
        let elapsed = max(0, date.timeIntervalSince(rotationStart))
        // 원래 각도에서 출발해 0.18초 동안 초당 한 바퀴까지 가속한다.
        let ramp = 0.18
        let speed = min(elapsed / ramp, 1)
        let turns = (ramp / 2) * speed * speed + max(0, elapsed - ramp)
        return .degrees(turns.truncatingRemainder(dividingBy: 1) * 360)
    }
}

private struct OverlayRefreshButtonStyle: ButtonStyle {
    let hovered: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let response = reduceMotion ? nil : Animation.easeOut(duration: 0.10)
        return configuration.label
            .foregroundStyle(hovered || configuration.isPressed ? .primary : .secondary)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(response, value: hovered)
            .animation(response, value: configuration.isPressed)
    }
}

/// 배경을 잡고 끌면 패널이 따라온다. 새로고침 버튼은 자기 제스처가 먼저라 그대로 눌린다.
/// macOS 27 부터 NSHostingView 가 마우스 다운을 직접 받아 버려서
/// `isMovableByWindowBackground` 만으로는 창이 끌리지 않는다.
/// 다른 앱을 쓰다 돌아온 첫 클릭은 패널을 key 로 만드는 데만 쓰여 제스처가 무시되므로,
/// 그 클릭으로도 바로 끌리도록 활성화 이벤트를 받는다.
/// 26 까지는 패널의 배경 드래그가 잘 되므로 그쪽은 건드리지 않는다. 위치를 잠그면 어느 쪽도 끌지 않는다.
private struct WindowDrag: ViewModifier {
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 27, *) {
            if enabled {
                content
                    .gesture(WindowDragGesture())
                    .allowsWindowActivationEvents(true)
            } else {
                content
            }
        } else {
            content
        }
    }
}

/// 고른 바탕을 패널 모양대로 깐다.
private struct Backdrop: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let background: OverlayBackground
    let shape: RoundedRectangle
    let interactive: Bool

    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), background == .liquidGlass {
            content
                .glassEffect(.clear.interactive(interactive), in: shape)
                // 맑은 유리 아래에 옅은 바탕을 두어 밝고 어두운 배경 모두에서 글자를 읽을 수 있게 한다.
                .background((colorScheme == .dark ? Color.black : Color.white)
                    .opacity(colorScheme == .dark ? 0.3 : 0.45), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.6), .white.opacity(0.08),
                                                .white.opacity(0.28)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
        } else {
            content.background(background.style, in: shape)
        }
        #else
        content.background(background.style, in: shape)
        #endif
    }
}

/// 분 단위 시계를 하위 뷰에 흘려보낸다.
private struct NowKey: EnvironmentKey {
    static let defaultValue = Date()
}

extension EnvironmentValues {
    var now: Date {
        get { self[NowKey.self] }
        set { self[NowKey.self] = newValue }
    }
}

private struct ProviderBlock: View {
    @ObservedObject var settings = Settings.shared
    let provider: Provider
    let usage: ProviderUsage?

    var body: some View {
        let scale = settings.overlayScale
        let selection = settings[keyPath: provider.overlayWindow]
        let gauges = selection.pick(from: usage?.gauges ?? [])
        VStack(alignment: .leading, spacing: 5 * scale) {
            if settings.overlayHeader {
                HStack(spacing: 5 * scale) {
                    Image(nsImage: provider.icon)
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .frame(width: 11 * scale, height: 11 * scale)
                        .foregroundStyle(settings[keyPath: provider.accent].color)
                    Text(usage?.name ?? provider.name)
                        .font(.system(size: 11 * scale, weight: .semibold))
                    Spacer(minLength: 4)
                    if settings.overlayPlan, let plan = usage?.plan {
                        Text(plan)
                            .font(.system(size: 9 * scale, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !gauges.isEmpty {
                ForEach(gauges) { gauge in
                    GaugeRow(gauge: gauge)
                }
            } else {
                Text(usage?.note ?? selection.emptyMessage(for: usage))
                    .font(.system(size: 9.5 * scale))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct GaugeRow: View {
    @Environment(\.now) private var now
    @ObservedObject var settings = Settings.shared
    let gauge: Gauge

    var body: some View {
        let scale = settings.overlayScale
        // API는 "쓴 양"을 준다. 모델은 원본 의미를 그대로 두고, 남은 양으로 볼지는 표시 단계에서만 고른다.
        let value = settings.overlayValue.percent(of: gauge)
        HStack(spacing: 6 * scale) {
            if settings.overlayLabels {
                Text(gauge.label)
                    .font(.system(size: 9.5 * scale))
                    .foregroundStyle(.secondary)
                    .frame(width: 46 * scale, alignment: .leading)
            }

            if settings.overlayBars {
                UsageBar(fraction: value / 100, color: settings.levelColor(of: gauge).color,
                         height: settings.overlayBarHeight)
            } else {
                Spacer(minLength: 0)
            }

            if settings.overlayPercent {
                Text("\(Int(value.rounded()))%")
                    .font(.system(size: 10 * scale, weight: .medium).monospacedDigit())
                    .frame(width: 32 * scale, alignment: .trailing)
            }

            if settings.overlayCountdown {
                Text(Format.remaining(until: gauge.resetsAt, from: now))
                    .font(.system(size: 9.5 * scale).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(width: 46 * scale, alignment: .trailing)
            }
        }
    }
}

/// 한도 막대. 오버레이와 상세 창이 같이 쓴다. 남은 양을 띄우면 줄어들고, 쓴 양을 띄우면 차오른다.
struct UsageBar: View {
    let fraction: Double
    let color: Color
    let height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(color).frame(width: geometry.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }
}
