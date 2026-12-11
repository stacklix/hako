import SwiftUI

struct ReferenceReturnPeriods: View {
    var values: [ReferenceIndexReturn]?
    var body: some View {
        HStack(spacing: 0) {
            ForEach(values ?? ReferenceIndexReturn.periods.map { .init(months: $0.0, label: $0.1, value: nil) }) { period in
                VStack(spacing: 4) {
                    Text(period.label).font(.caption2).foregroundStyle(.secondary)
                    Text(ReferenceFormatting.number(period.value, signed: true) + (period.value == nil ? "" : "%"))
                        .font(.caption2.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
                        .foregroundStyle(period.value == nil || period.value == 0 ? Color.secondary : period.value! > 0 ? Color.red : Color.green)
                }.frame(maxWidth: .infinity)
            }
        }.padding(.horizontal, 2)
    }
}

struct ReferenceScreen<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }.padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .top)
        }.background(HakoStyle.background)
    }
}
struct ReferenceCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) { content }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(15).background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
    }
}
struct ReferenceTitle: View {
    let title: String
    var subtitle = ""
    init(_ title: String, subtitle: String = "") { self.title = title; self.subtitle = subtitle }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
struct ReferenceChevron: View {
    var body: some View { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
}
struct ReferencePageRow: View {
    let title: String
    let symbol: String
    var subtitle = ""
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
            ReferenceTitle(title, subtitle: subtitle); Spacer(minLength: 0); ReferenceChevron()
        }.frame(minHeight: 44).contentShape(Rectangle())
    }
}
struct ReferenceField: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    @Binding var text: String
    var axis: Axis = .horizontal
    var keyboard: UIKeyboardType = .default
    @FocusState private var focused: Bool
    init(_ title: String, text: Binding<String>, axis: Axis = .horizontal, keyboard: UIKeyboardType = .default) {
        self.title = title; _text = text; self.axis = axis; self.keyboard = keyboard
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            TextField("", text: $text, axis: axis).keyboardType(keyboard).focused($focused).accessibilityLabel(title)
        }.padding(.vertical, 8).hakoFormRow().contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if isEnabled { focused = true } })
    }
}
