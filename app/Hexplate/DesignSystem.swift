import Charts
import SwiftUI

/// Spacing and corner-radius tokens derived from SnowUI's 4-pt grid and adapted to Apple HIG.
enum DesignTokens {
    static let screenMargin: CGFloat = 16
    static let sectionSpacing: CGFloat = 14
    static let kpiGap: CGFloat = 8
    static let cardPadding: CGFloat = 16
    static let cardContentGap: CGFloat = 12

    /// The iOS 26 inset-grouped section radius: a smaller one loses its border corners in a `List` row.
    static let panelRadius: CGFloat = 26
    static let cardRadius: CGFloat = 18
    static let insetRadius: CGFloat = 12
    static let barRadius: CGFloat = 10
}

// MARK: - List Bento Modifiers (Preserves Native List Swipe, Reorder, Search & Virtualization)

extension View {
    /// Applies Hexplate's quiet-luxury canvas to a `List` without interfering with iOS 26
    /// Liquid Glass scroll-edge blur, navigation bars, or `tabViewBottomAccessory`.
    func bentoListCanvas() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.Surface.canvas)
            .listSectionSpacing(DesignTokens.sectionSpacing)
    }

    /// Styles native multi-row `List` sections with Hexplate's borderless card surface while
    /// keeping `NavigationLink`, `.swipeActions`, `.onMove`, and VoiceOver row navigation intact.
    func bentoRowSurface() -> some View {
        listRowBackground(Theme.Surface.card)
    }

    /// Removes standard list row chrome for single-row custom containers such as an `EditorialPanel`
    /// or a `TelemetryStrip`.
    func bentoFlushSection() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

// MARK: - QuietInlineTabs

/// SnowUI-inspired text-only tab selector for card headers and section controls.
/// Uses `.buttonStyle(.borderless)` so multiple tabs work safely inside `List` rows,
/// and switches to a vertical stack via `ViewThatFits` when Accessibility text sizes exceed one line.
struct QuietInlineTabs<Selection: Hashable>: View {
    struct Option: Identifiable {
        let value: Selection
        let title: LocalizedStringKey
        var id: Selection { value }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let label: LocalizedStringKey
    let options: [Option]
    @Binding var selection: Selection
    /// Where a tab sits in its 44pt target.
    var tabAlignment: Alignment = .leading

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                tabButtons(vertical: false)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 4) {
                tabButtons(vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func tabButtons(vertical: Bool) -> some View {
        ForEach(options) { option in
            let isSelected = option.value == selection
            let position = (options.firstIndex(where: { $0.value == option.value }) ?? 0) + 1

            Button {
                if reduceMotion {
                    selection = option.value
                } else {
                    withAnimation(.snappy(duration: 0.2)) {
                        selection = option.value
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(option.title)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Theme.Ink.primary : Theme.Ink.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: !vertical, vertical: true)
                    Capsule()
                        .fill(isSelected ? Theme.accent : Color.clear)
                        .frame(height: 2)
                }
                .frame(maxWidth: vertical ? .infinity : nil, minHeight: 44, alignment: tabAlignment)
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityValue(Text("\(position) of \(options.count)"))
        }
    }
}

// MARK: - StatusPill

/// Status capsule: 10% tinted fill with a hairline border, which alone grows under Increase Contrast.
struct StatusPill: View {
    @Environment(\.colorSchemeContrast) private var contrast

    private let label: Text
    var color: Color = Theme.accent
    var systemImage: String? = nil

    init(text: LocalizedStringKey, color: Color = Theme.accent, systemImage: String? = nil) {
        self.label = Text(text)
        self.color = color
        self.systemImage = systemImage
    }

    init(verbatim: String, color: Color = Theme.accent, systemImage: String? = nil) {
        self.label = Text(verbatim: verbatim)
        self.color = color
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            label
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.10), in: Capsule())
        .overlay(
            Capsule().strokeBorder(color.opacity(contrast == .increased ? 0.55 : 0.22), lineWidth: contrast == .increased ? 1 : 0.5)
        )
    }
}

// MARK: - Precision Editorial primitives

/// A 1pt rule, darker under Increase Contrast.
struct HairlineRule: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(contrast == .increased ? Theme.Ink.cardBorderHighContrast : Theme.Ink.hairline)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

private struct EditorialFrame: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.panelRadius, style: .continuous)
        content
            .background(Theme.Surface.card, in: shape)
            .overlay {
                shape
                    .strokeBorder(contrast == .increased ? Theme.Ink.cardBorderHighContrast : Theme.Ink.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Section heading: tracked capitals in English; Chinese and Japanese stay as written,
    /// medium weight and untracked.
    @ViewBuilder
    func editorialHeader() -> some View {
        let heading = foregroundStyle(Theme.Ink.primary).accessibilityAddTraits(.isHeader)
        if Theme.language == "en" {
            heading.font(.footnote.weight(.bold)).textCase(.uppercase).tracking(0.8)
        } else {
            heading.font(.subheadline.weight(.medium))
        }
    }
}

/// Flat hairline-framed panel. Single-row content only: keep multi-row lists as native `Section`s
/// with `.bentoRowSurface()`.
struct EditorialPanel<Trailing: View, Content: View>: View {
    let title: LocalizedStringKey?
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(
        title: LocalizedStringKey? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.cardContentGap) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).editorialHeader()
                    Spacer(minLength: 4)
                    trailing()
                }
            }
            content()
        }
        .padding(DesignTokens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(EditorialFrame())
    }
}

extension EditorialPanel where Trailing == EmptyView {
    init(title: LocalizedStringKey? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

/// A framed row of `LedgerMetricCell`s divided by vertical hairlines; one column at
/// Accessibility text sizes. Eager stacks re-identified by size, so a self-sizing `List` row
/// remeasures after a live Dynamic Type change, even on a tab that was off screen.
struct TelemetryStrip<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 0))

        layout {
            Group(subviews: content()) { cells in
                ForEach(cells) { cell in
                    // Fills the row's height, so the rule on its leading edge runs the whole strip.
                    cell
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: stacked ? .top : .leading) {
                            if cell.id != cells.first?.id {
                                HairlineRule(vertical: !stacked)
                            }
                        }
                }
            }
        }
        // The strip is as tall as its tallest cell, not as tall as it is offered.
        .fixedSize(horizontal: false, vertical: true)
        .modifier(EditorialFrame())
        .id(typeSize)
    }
}

/// One figure in a ledger: label, value in aligned digits, optional change pill, goal bar and note.
struct LedgerMetricCell: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    let title: LocalizedStringKey
    let value: String
    var delta: String? = nil
    var deltaColor: Color = Theme.accent
    var progress: Double? = nil
    var note: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) { cell }
                .buttonStyle(.borderless)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
        } else {
            cell.accessibilityElement(children: .combine)
        }
    }

    private var cell: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.Ink.secondary)
            Text(verbatim: value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.primary)
            if let delta, !delta.isEmpty {
                StatusPill(verbatim: delta, color: deltaColor)
            }
            if let progress {
                ProgressView(value: min(max(progress, 0), 1))
                    .tint(Theme.accent)
            }
            if let note {
                Text(verbatim: note)
                    .font(.caption2)
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }
}

/// In-page segment switcher: underlined tabs on a hairline rail. Never a stand-in for `TabView`.
struct SectionTabRail<Selection: Hashable>: View {
    let label: LocalizedStringKey
    let options: [QuietInlineTabs<Selection>.Option]
    @Binding var selection: Selection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuietInlineTabs(label: label, options: options, selection: $selection, tabAlignment: .bottomLeading)
            HairlineRule()
        }
        .padding(.horizontal, 12)
    }
}

// MARK: - SelectedBarChart (Tap-Only Highlighted Bar Chart)

/// Identifiable datum for `SelectedBarChart`.
/// Pass week-start dates in `date` so `BarMark(unit: .weekOfYear)` and week-bucket tap snapping align.
struct SelectedBarDatum: Identifiable, Sendable {
    let id: String
    let date: Date
    let value: Double
    let valueText: String
    let axisLabel: String
    let spokenLabel: String
}

/// SnowUI-inspired bar chart: fat rounded bars in WCAG-compliant neutral `Surface.chartTrack`
/// with a single selected bar highlighted in `Theme.accent` and topped by an inverted value capsule.
/// Selection is tap-only (`SpatialTapGesture`) so vertical `List` scrolling is never captured.
struct SelectedBarChart: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let data: [SelectedBarDatum]
    let yAxisTitle: String
    let accessibilityTitle: LocalizedStringKey
    var height: CGFloat = 176

    @State private var selectedId: String?

    private var activeId: String? {
        if let selectedId, data.contains(where: { $0.id == selectedId }) {
            return selectedId
        }
        return data.last(where: { $0.value > 0 })?.id ?? data.last?.id
    }

    var body: some View {
        let currentId = activeId

        Chart(data) { item in
            let isSelected = item.id == currentId
            let barFill: AnyShapeStyle = if isSelected {
                if reduceTransparency {
                    AnyShapeStyle(Theme.accent)
                } else {
                    AnyShapeStyle(
                        LinearGradient(
                            colors: [Theme.accent, Theme.accent.opacity(0.84)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            } else {
                AnyShapeStyle(Theme.Surface.chartTrack)
            }

            BarMark(
                x: .value("Period", item.date, unit: .weekOfYear),
                y: .value(yAxisTitle, item.value)
            )
            .cornerRadius(DesignTokens.barRadius)
            .foregroundStyle(barFill)
            .annotation(
                position: .top,
                spacing: 6,
                overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
            ) {
                if isSelected {
                    Text(verbatim: item.valueText)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.Surface.valueCapsuleInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.Surface.valueCapsule, in: Capsule())
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(Text(verbatim: item.spokenLabel))
            .accessibilityValue(Text(verbatim: item.valueText))
        }
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Theme.locale))
                    .foregroundStyle(Theme.Ink.tertiary)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(.rect)
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { tap in
                                guard let plotFrame = proxy.plotFrame else { return }
                                let frame = geometry[plotFrame]
                                let x = tap.location.x - frame.origin.x
                                guard x >= 0, x <= frame.size.width,
                                      let tappedDate = proxy.value(atX: x, as: Date.self),
                                      let nearest = nearestDatum(to: tappedDate) else { return }
                                if reduceMotion {
                                    selectedId = nearest.id
                                } else {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        selectedId = nearest.id
                                    }
                                }
                            }
                    )
            }
        }
        .padding(.top, 22)
        .frame(height: height)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: currentId)
        .accessibilityLabel(accessibilityTitle)
    }

    /// Snaps a tapped plot date to the datum whose `weekOfYear` interval contains it,
    /// falling back to the closest datum if the tap lands between or outside buckets.
    private func nearestDatum(to date: Date) -> SelectedBarDatum? {
        let calendar = Calendar.current
        if let containing = data.first(where: { datum in
            calendar.dateInterval(of: .weekOfYear, for: datum.date)?.contains(date) == true
        }) {
            return containing
        }
        return data.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

// MARK: - QuietSplineChart (Smooth No-Grid Line + Area Chart)

/// Identifiable datum for `QuietSplineChart`.
struct QuietSplineDatum: Identifiable, Sendable {
    let id: String
    let date: Date
    let value: Double
    let series: Int
    let valueText: String
    let spokenLabel: String
    let emphasized: Bool

    init(
        id: String,
        date: Date,
        value: Double,
        series: Int = 0,
        valueText: String,
        spokenLabel: String,
        emphasized: Bool = false
    ) {
        self.id = id
        self.date = date
        self.value = value
        self.series = series
        self.valueText = valueText
        self.spokenLabel = spokenLabel
        self.emphasized = emphasized
    }
}

/// SnowUI-inspired spline line chart with subtle gradient area fill, hollow ringed point markers,
/// quiet axis typography, and an optional dashed goal rule.
struct QuietSplineChart: View {
    let data: [QuietSplineDatum]
    let yAxisTitle: String
    let accessibilityTitle: LocalizedStringKey
    var goalLine: Double? = nil
    var xDomain: ClosedRange<Date>? = nil
    var includesZeroY: Bool = true
    var height: CGFloat = 170

    /// Explicit Y domain when `includesZeroY == false`, so `AreaMark` anchors to `lowerBound`
    /// instead of implicitly pulling `0` into the axis and flattening tight trends.
    private var zoomedYDomain: ClosedRange<Double>? {
        guard !includesZeroY, !data.isEmpty else { return nil }
        var values = data.map(\.value)
        if let goalLine, goalLine > 0 {
            values.append(goalLine)
        }
        guard let minVal = values.min(), let maxVal = values.max() else { return nil }
        let span = maxVal - minVal
        let pad = span > 0 ? max(span * 0.18, abs(maxVal) * 0.005) : max(abs(maxVal) * 0.05, 1.0)
        let rawLower = minVal - pad
        let lower = minVal >= 0 ? max(0, rawLower) : rawLower
        let upper = maxVal + pad
        return lower < upper ? lower...upper : (lower - 1)...(upper + 1)
    }

    var body: some View {
        let yDomain = zoomedYDomain
        let areaGradient = LinearGradient(
            colors: [Theme.accent.opacity(0.18), Theme.accent.opacity(0.0)],
            startPoint: .top,
            endPoint: .bottom
        )

        Chart {
            ForEach(data) { point in
                if let yDomain {
                    AreaMark(
                        x: .value("Date", point.date),
                        yStart: .value(yAxisTitle, yDomain.lowerBound),
                        yEnd: .value(yAxisTitle, point.value),
                        series: .value("Run", point.series)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(areaGradient)
                    .accessibilityHidden(true)
                } else {
                    AreaMark(
                        x: .value("Date", point.date),
                        y: .value(yAxisTitle, point.value),
                        series: .value("Run", point.series)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(areaGradient)
                    .accessibilityHidden(true)
                }

                LineMark(
                    x: .value("Date", point.date),
                    y: .value(yAxisTitle, point.value),
                    series: .value("Run", point.series)
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)

                PointMark(
                    x: .value("Date", point.date),
                    y: .value(yAxisTitle, point.value)
                )
                .symbolSize(point.emphasized ? 64 : 36)
                .foregroundStyle(point.emphasized ? Theme.accent : Theme.Surface.card)
                .symbol {
                    if point.emphasized {
                        Circle()
                            .fill(Theme.accent)
                            .overlay(Circle().stroke(Theme.Surface.card, lineWidth: 1.75))
                            .frame(width: 9, height: 9)
                    } else {
                        Circle()
                            .fill(Theme.Surface.card)
                            .overlay(Circle().stroke(Theme.accent, lineWidth: 2))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityLabel(Text(verbatim: point.spokenLabel))
                .accessibilityValue(Text(verbatim: point.valueText))
            }

            if let goalLine, goalLine > 0 {
                RuleMark(y: .value("Goal", goalLine))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Theme.Ink.tertiary)
            }
        }
        .modifier(QuietChartYScale(domain: yDomain, includesZero: includesZeroY))
        .modifier(QuietChartXDomain(domain: xDomain))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Theme.locale))
                    .foregroundStyle(Theme.Ink.tertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(Theme.Ink.hairline)
                AxisValueLabel().foregroundStyle(Theme.Ink.tertiary)
            }
        }
        .frame(height: height)
        .accessibilityLabel(accessibilityTitle)
    }
}

private struct QuietChartYScale: ViewModifier {
    let domain: ClosedRange<Double>?
    let includesZero: Bool

    func body(content: Content) -> some View {
        if let domain {
            content.chartYScale(domain: domain)
        } else {
            content.chartYScale(domain: .automatic(includesZero: includesZero))
        }
    }
}

private struct QuietChartXDomain: ViewModifier {
    let domain: ClosedRange<Date>?

    func body(content: Content) -> some View {
        if let domain {
            content.chartXScale(domain: domain)
        } else {
            content
        }
    }
}

#Preview("Precision Editorial") {
    struct Demo: View {
        @State private var tab = 0

        var body: some View {
            ScrollView {
                VStack(spacing: DesignTokens.sectionSpacing) {
                    SectionTabRail(
                        label: "Range",
                        options: [.init(value: 0, title: "1M"), .init(value: 1, title: "6M"), .init(value: 2, title: "1Y")],
                        selection: $tab
                    )
                    TelemetryStrip {
                        LedgerMetricCell(title: "Readiness", value: "86", delta: "Ready")
                        LedgerMetricCell(title: "This week", value: "3 / 4")
                        LedgerMetricCell(title: "Protein", value: "120 g", delta: "75%")
                    }
                    EditorialPanel(title: "Weekly Volume") {
                        StatusPill(text: "On track")
                    } content: {
                        Text(verbatim: "14,850 kg").monospacedDigit()
                    }
                }
                .padding(DesignTokens.screenMargin)
            }
            .background(Theme.Surface.canvas)
        }
    }
    return Demo()
}

#Preview("Quiet-Luxury Design System") {
    struct Demo: View {
        @State private var tab = 0
        private let bars: [SelectedBarDatum] = (0..<6).map { i in
            let d = Calendar.current.date(byAdding: .weekOfYear, value: i - 5, to: .now) ?? .now
            let v = Double([8400, 11200, 9600, 13400, 12100, 14850][i])
            return SelectedBarDatum(
                id: "w\(i)",
                date: d,
                value: v,
                valueText: "\(Int(v)) kg",
                axisLabel: "W\(i + 1)",
                spokenLabel: "Week \(i + 1)"
            )
        }

        var body: some View {
            List {
                Section {
                    EditorialPanel(title: "Weekly Volume") {
                        StatusPill(text: "On track")
                    } content: {
                        QuietInlineTabs(
                            label: "Range",
                            options: [.init(value: 0, title: "1M"), .init(value: 1, title: "6M"), .init(value: 2, title: "1Y")],
                            selection: $tab
                        )
                        SelectedBarChart(data: bars, yAxisTitle: "Volume", accessibilityTitle: "Weekly volume")
                    }
                }
                .bentoFlushSection()
            }
            .bentoListCanvas()
        }
    }
    return Demo()
}
