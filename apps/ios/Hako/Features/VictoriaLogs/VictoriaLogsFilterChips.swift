import SwiftUI

struct VLogsFilterChips: View {
    @ObservedObject var store: VLogsStore
    var body: some View {
        VLogsChipLayout() {
            ForEach(store.query.editableFilters.activeKeys) { key in
                HStack(spacing: 4) {
                    Text(key.title + " · " + store.query.editableFilters[key].summary(key)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                    Button { store.removeFilter(key) } label: { Image(systemName: "xmark").font(.system(size: 9)).frame(minWidth: 30, minHeight: 32) }.accessibilityLabel("移除\(key.title)筛选")
                }.font(.system(size: 11)).padding(.leading, 8).foregroundStyle(Color.accentColor).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }
}

private struct VLogsChipLayout: Layout {
    private let gap: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        let frames = frames(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = frames(width: bounds.width, subviews: subviews)
        for (index, frame) in positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        return subviews.map { view in
            let intrinsic = view.sizeThatFits(.unspecified)
            let size = view.sizeThatFits(ProposedViewSize(width: min(width, intrinsic.width), height: nil))
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + gap; rowHeight = 0 }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + gap; rowHeight = max(rowHeight, size.height)
            return frame
        }
    }
}
