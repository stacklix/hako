import SwiftUI
import UIKit

private struct MihomoComparisonDocuments: Sendable {
    let before: MihomoComparisonText
    let after: MihomoComparisonText
    let difference: MihomoComparisonText
    static func prepare(before: String, after: String, isNewFile: Bool) throws -> Self {
        try Task.checkCancellation()
        let original = before.isEmpty ? MihomoJSON.object([:]) : try MihomoGroupEngine.document(before).data
        let intended = try MihomoGroupEngine.document(after).data
        let old = before.isEmpty ? "" : try MihomoGroupEngine.yaml(original)
        let new = try MihomoGroupEngine.yaml(intended)
        try Task.checkCancellation()
        let lines = MihomoFileDifference.lines(before: old, after: new)
        return .init(before: .init(text: old.isEmpty ? (isNewFile ? "（文件尚未创建）" : "（空文件）") : old),
                     after: .init(text: new), difference: .init(lines: lines))
    }
}

struct MihomoFileComparisonView: View {
    let name: String
    let before: String
    let after: String
    var isNewFile = false
    @State private var selection = 0
    @State private var documents: MihomoComparisonDocuments?
    @State private var error: String?
    private struct Input: Hashable { let before: String; let after: String; let isNewFile: Bool }
    var body: some View {
        Section {
            Text(name).font(.subheadline.weight(.medium)).hakoFormRow()
            Picker("文件对比方式", selection: $selection) {
                Text("差异").tag(0); Text("变更前").tag(1); Text("变更后").tag(2)
            }.pickerStyle(.segmented).hakoFormRow()
            if let error { MihomoNotice(text: error, error: true).hakoFormRow() }
            else if let documents {
                MihomoComparisonReader(document: selection == 1 ? documents.before : selection == 2 ? documents.after : documents.difference)
                    .frame(height: 420).hakoFormRow().privacySensitive()
            } else { ProgressView("正在生成配置对比…").hakoFormRow() }
        } header: { Text("文件内容对比") } footer: {
            Text("红色 − 表示删除，绿色 + 表示新增。上下滚动阅读，左右滑动查看长行，长按可选择复制。为便于比较已统一 YAML 格式。")
        }
        .task(id: Input(before: before, after: after, isNewFile: isNewFile)) {
            documents = nil; error = nil
            let old = before, new = after, creating = isNewFile
            let work = Task.detached(priority: .userInitiated) {
                try MihomoComparisonDocuments.prepare(before: old, after: new, isNewFile: creating)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
                try Task.checkCancellation()
                documents = result
            } catch is CancellationError { }
            catch { self.error = "文件对比生成失败，请返回重新读取配置。" }
        }
    }
}

/// TextKit lays out a bounded, selectable viewport instead of thousands of
/// eager SwiftUI Text rows inside one unbounded List cell.
private struct MihomoComparisonReader: UIViewRepresentable {
    let document: MihomoComparisonText
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MihomoComparisonTextView {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        // A bounded reader needs the complete document extent for scrolling.
        layout.allowsNonContiguousLayout = false
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false; container.heightTracksTextView = false; container.lineFragmentPadding = 0
        storage.addLayoutManager(layout); layout.addTextContainer(container)
        let view = MihomoComparisonTextView(frame: .zero, textContainer: container)
        view.isEditable = false; view.isSelectable = true; view.isScrollEnabled = true
        view.backgroundColor = .clear; view.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
        view.alwaysBounceVertical = true; view.isDirectionalLockEnabled = true
        view.showsVerticalScrollIndicator = true; view.showsHorizontalScrollIndicator = true
        view.contentInsetAdjustmentBehavior = .never
        view.dataDetectorTypes = []; view.writingToolsBehavior = .none
        view.accessibilityLabel = "配置内容"
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MihomoComparisonTextView, context: Context) -> CGSize? {
        // Never let a List row use the text's full height as its viewport.
        CGSize(width: proposal.width ?? uiView.bounds.width, height: proposal.height ?? 420)
    }
    func updateUIView(_ view: MihomoComparisonTextView, context: Context) {
        _ = dynamicTypeSize
        let font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        guard context.coordinator.id != document.id || context.coordinator.fontSize != font.pointSize else { return }
        let changedDocument = context.coordinator.id != document.id
        let text = NSMutableAttributedString(string: document.text, attributes: [.font: font, .foregroundColor: UIColor.label])
        for highlight in document.highlights {
            let color: UIColor = highlight.kind == .removed ? .systemRed : .systemGreen
            text.addAttributes([.foregroundColor: color, .backgroundColor: color.withAlphaComponent(0.08)], range: highlight.range)
        }
        view.columnCount = document.maximumLineLength; view.columnWidth = font.pointSize
        view.attributedText = text
        if changedDocument { view.setContentOffset(.zero, animated: false) }
        view.invalidateDocumentLayout()
        context.coordinator.id = document.id; context.coordinator.fontSize = font.pointSize
    }
    final class Coordinator { var id: UUID?; var fontSize: CGFloat = 0 }
}

private final class MihomoComparisonTextView: UITextView {
    var columnCount = 0
    var columnWidth: CGFloat = 13
    private var needsDocumentLayout = true
    func invalidateDocumentLayout() { needsDocumentLayout = true; setNeedsLayout() }
    override func layoutSubviews() {
        let width = max(bounds.width - textContainerInset.left - textContainerInset.right, CGFloat(columnCount) * columnWidth + 1)
        if textContainer.size.width != width { textContainer.size.width = width; needsDocumentLayout = true }
        super.layoutSubviews()
        guard needsDocumentLayout, bounds.width > 0, bounds.height > 0 else { return }
        needsDocumentLayout = false
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        contentSize = CGSize(width: max(bounds.width, ceil(used.maxX + textContainerInset.left + textContainerInset.right)),
                             height: max(bounds.height, ceil(max(used.maxY, layoutManager.extraLineFragmentRect.maxY)
                                + textContainerInset.top + textContainerInset.bottom)))
    }
}
