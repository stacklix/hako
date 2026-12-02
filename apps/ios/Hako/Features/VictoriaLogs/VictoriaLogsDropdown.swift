import SwiftUI

/// The same compact menu presentation used by the asset overview.
struct VLogsDropdown<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }
    let title: String
    let valueText: String
    let options: [Option]
    @Binding var selection: Value
    var maxLabelWidth: CGFloat? = nil
    var showsTitle = false

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options) { option in Text(option.title).tag(option.value) }
            }
        } label: {
            HStack(spacing: 5) {
                if showsTitle { Text(title); Spacer(minLength: 12) }
                Text(valueText).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: maxLabelWidth)
                    .foregroundStyle(showsTitle ? .secondary : .primary)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .font(showsTitle ? .subheadline : .system(size: 12))
            .fixedSize(horizontal: !showsTitle && maxLabelWidth == nil, vertical: false)
            .frame(maxWidth: showsTitle ? .infinity : nil, minHeight: 36)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .tint(.primary)
        .accessibilityLabel(title).accessibilityValue(valueText)
        .accessibilityHint("展开选项列表")
    }
}
