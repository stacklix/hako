import SwiftUI
import UIKit
import WebKit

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

private struct MihomoComparisonReader: UIViewRepresentable {
    let document: MihomoComparisonText
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.dataDetectorTypes = []
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.isDirectionalLockEnabled = true
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        _ = dynamicTypeSize
        let fontSize = UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 13)
        guard context.coordinator.id != document.id || context.coordinator.fontSize != fontSize else { return }
        context.coordinator.id = document.id
        context.coordinator.fontSize = fontSize
        view.loadHTMLString(document.html(fontSize: Double(fontSize)), baseURL: nil)
    }

    final class Coordinator {
        var id: UUID?
        var fontSize: CGFloat = 0
    }
}
