import SwiftUI

struct AssistantPreviewTab: Identifiable {
    let id: String
    let title: String
    let type: AssistantPreviewType
}

struct AssistantPreviewTypeBadge: View {
    let type: AssistantPreviewType

    private var color: Color {
        switch type.tone {
        case .buy: .green
        case .sell: .red
        case .neutral: HakoStyle.muted
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol = type.symbol { Image(systemName: symbol) }
            Text(type.title)
        }
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct AssistantPreviewTabs: View {
    let items: [AssistantPreviewTab]
    @Binding var selection: String
    var onSelection: () -> Void = {}

    var body: some View {
        if items.count > 1 {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            Button {
                                guard selection != item.id else { return }
                                onSelection()
                                selection = item.id
                            } label: {
                                HStack(spacing: 6) {
                                    Text("\(index + 1)")
                                        .font(.subheadline.weight(selection == item.id ? .semibold : .regular))
                                    AssistantPreviewTypeBadge(type: item.type)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(selection == item.id ? HakoStyle.background : .clear, in: RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .bottom) {
                                    if selection == item.id { Rectangle().frame(height: 2).padding(.horizontal, 10) }
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("第 \(index + 1) 项，\(item.type.title)，\(item.title)")
                            .accessibilityAddTraits(selection == item.id ? .isSelected : [])
                            .id(item.id)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selection) { _, value in reader.scrollTo(value, anchor: .center) }
            }
        }
    }
}
