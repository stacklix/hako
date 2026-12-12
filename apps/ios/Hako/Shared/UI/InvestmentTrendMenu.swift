import SwiftUI

enum HakoChartMenuStyle {
    static let tint = HakoStyle.adaptive(0x514298, 0xc5b7ff)
    static let selection = HakoStyle.adaptive(0xf0eef8, 0x2b2936)
}

struct InvestmentTrendMenu<Option: Hashable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    @Binding var isExpanded: Bool
    var menuAlignment: Alignment = .topTrailing
    var usesOverlayHost = false
    let label: (Option) -> String

    var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 5) { Text(label(selection)); Image(systemName: "chevron.down").font(.caption2) }
                .font(.caption.weight(.medium)).foregroundStyle(HakoChartMenuStyle.tint).frame(minHeight: 38)
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        .accessibilityValue(label(selection) + (isExpanded ? "，已展开" : "，已收起"))
        .overlay(alignment: menuAlignment) {
            if isExpanded && !usesOverlayHost { optionsPanel.offset(y: 43) }
        }
        .anchorPreference(key: InvestmentTrendMenuAnchorKey.self, value: .bounds) { anchor in
            usesOverlayHost && isExpanded ? InvestmentTrendMenuAnchor(
                bounds: anchor, panel: AnyView(optionsPanel), initialHeight: CGFloat(options.count * 46 + 8),
                dismiss: { isExpanded = false }) : nil
        }
        .zIndex(isExpanded ? 20 : 0)
    }

    private var optionsPanel: some View {
        VStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button { selection = option; isExpanded = false } label: {
                    HStack(spacing: 12) {
                        Text(label(option)); Spacer(minLength: 4)
                        if selection == option { Image(systemName: "checkmark").font(.caption) }
                    }
                    .font(.subheadline)
                    .foregroundStyle(selection == option ? HakoChartMenuStyle.tint : Color.primary)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(selection == option ? HakoChartMenuStyle.selection : .clear,
                                in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(5).frame(width: 174)
        .background(HakoStyle.adaptive(0xffffff, 0x323237), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(HakoStyle.line, lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
        .accessibilityElement(children: .contain).accessibilityLabel(title + "选项")
        .accessibilityAction(.escape) { isExpanded = false }.zIndex(20)
    }
}

// Form rows clip their own overlays. Resolve the same menu panel above the Form
// instead of introducing a system popover with a different shape and padding.
private struct InvestmentTrendMenuAnchor {
    let bounds: Anchor<CGRect>
    let panel: AnyView
    let initialHeight: CGFloat
    let dismiss: () -> Void
}

private struct InvestmentTrendMenuAnchorKey: PreferenceKey {
    static var defaultValue: InvestmentTrendMenuAnchor? { nil }
    static func reduce(value: inout InvestmentTrendMenuAnchor?, nextValue: () -> InvestmentTrendMenuAnchor?) {
        value = nextValue() ?? value
    }
}

extension View {
    func investmentTrendMenuOverlay() -> some View {
        overlayPreferenceValue(InvestmentTrendMenuAnchorKey.self) { menu in
            if let menu {
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: menu.dismiss)
                    InvestmentTrendMenuPanel(menu: menu, bounds: geometry[menu.bounds], available: geometry.size)
                }
            }
        }
    }
}

private struct InvestmentTrendMenuPanel: View {
    let menu: InvestmentTrendMenuAnchor
    let bounds: CGRect
    let available: CGSize
    @State private var measuredHeight: CGFloat = 0

    var body: some View {
        let height = min(measuredHeight > 0 ? measuredHeight : menu.initialHeight, max(1, available.height - 16))
        let below = bounds.maxY + 5
        let top = below + height <= available.height - 8 ? below : max(8, bounds.minY - height - 5)
        ScrollView {
            menu.panel.fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeight = $0 }
        }
        .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
        .frame(width: 174, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
        .offset(x: max(8, min(bounds.maxX - 174, available.width - 182)), y: top)
        .accessibilityAction(.escape, menu.dismiss)
    }
}
