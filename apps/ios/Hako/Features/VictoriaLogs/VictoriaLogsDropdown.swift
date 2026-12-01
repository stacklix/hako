import SwiftUI

/// Log filters use a compact custom list so the system picker does not impose
/// its own text size, double chevrons or wrapping on the selected value.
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
    @State private var open = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                Text(valueText).lineLimit(1).truncationMode(.middle).frame(maxWidth: maxLabelWidth)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            }
            .font(.system(size: 12)).foregroundStyle(.primary)
            .fixedSize(horizontal: maxLabelWidth == nil, vertical: false)
            .frame(minHeight: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(valueText).accessibilityHint("展开选项列表")
        .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 5)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(options) { option in
                            Button {
                                selection = option.value
                                open = false
                            } label: {
                                HStack(spacing: 10) {
                                    Text(option.title).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    if option.value == selection { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.blue) }
                                }
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .padding(.horizontal, 10).contentShape(Rectangle())
                                .background(option.value == selection ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(option.value == selection ? .isSelected : [])
                        }
                    }
                }.frame(height: min(CGFloat(options.count) * 42, 294))
            }
            .padding(8).frame(width: 224)
            .presentationCompactAdaptation(.popover)
            .presentationBackground(Color(.secondarySystemGroupedBackground))
        }
        .onDisappear { open = false }
        .onChange(of: enabled) { _, value in if !value { open = false } }
    }
}
