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
    var usesPopover = false
    let label: (Option) -> String

    var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 5) { Text(label(selection)); Image(systemName: "chevron.down").font(.caption2) }
                .font(.caption.weight(.medium)).foregroundStyle(HakoChartMenuStyle.tint).frame(minHeight: 38)
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        .accessibilityValue(label(selection) + (isExpanded ? "，已展开" : "，已收起"))
        .overlay(alignment: menuAlignment) {
            if isExpanded && !usesPopover { optionsPanel.offset(y: 43) }
        }
        .popover(isPresented: Binding(get: { usesPopover && isExpanded }, set: { if usesPopover { isExpanded = $0 } }), arrowEdge: .top) {
            optionsPanel.presentationCompactAdaptation(.popover)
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
