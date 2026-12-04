import SwiftUI

struct HakoLabeledValue: View {
    let label: String
    let value: String
    var monospaced = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(monospaced ? .footnote.monospaced() : .body).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keep compact facts on one row, but give long addresses the full content width.
struct HakoAdaptiveValueRow: View {
    let title: String
    let value: String
    var titleColor: Color = .secondary

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                Text(title).foregroundStyle(titleColor).fixedSize()
                Spacer(minLength: 6)
                Text(value).multilineTextAlignment(.trailing).fixedSize().textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).foregroundStyle(titleColor)
                Text(value).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .lineLimit(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
