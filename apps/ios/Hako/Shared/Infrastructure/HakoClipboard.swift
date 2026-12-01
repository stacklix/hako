import UIKit
import Combine

@MainActor enum HakoClipboard {
    // Only explicit copy actions call this API. Never observe/read the global
    // pasteboard to collect content copied by another app.
    static func copy(_ text: String, source: String = "App 内复制", sensitive: Bool = false,
                     localOnly: Bool = false, expirationDate: Date? = nil) {
        write(text, localOnly: localOnly, expirationDate: expirationDate)
        HakoClipboardStore.shared.record(text, source: source, sensitive: sensitive, localOnly: localOnly)
    }

    // History replay is deliberately one-way: it does not re-enter the host's
    // record API, update timestamps/order, or initiate any child-app action.
    static func recopy(_ entry: HakoClipboardEntry) {
        write(entry.text, localOnly: entry.localOnly || entry.sensitive,
              expirationDate: entry.sensitive ? Date.now.addingTimeInterval(120) : nil)
    }

    private static func write(_ text: String, localOnly: Bool, expirationDate: Date?) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: localOnly]
        if let expirationDate { options[.expirationDate] = expirationDate }
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: options)
    }
}

@MainActor final class HakoClipboardStore: ObservableObject {
    static let shared = HakoClipboardStore()
    @Published private(set) var entries: [HakoClipboardEntry] = []
    @Published private(set) var error: String?
    private var history = HakoClipboardHistory()
    private var loaded = false
    private let disk: HakoClipboardDisk
    private var operation: Task<Void, Never>?

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("Clipboard/history.json")) {
        disk = HakoClipboardDisk(file: file)
        retry()
    }

    func retry() { update { _ in } }
    func record(_ text: String, source: String, sensitive: Bool, localOnly: Bool) {
        guard !text.isEmpty else { return }
        let date = Date.now
        update { try $0.record(text, source: source, sensitive: sensitive, localOnly: localOnly, at: date) }
    }
    func remove(_ id: UUID) { update { $0.remove(id) } }

    private func update(_ change: @escaping (inout HakoClipboardHistory) throws -> Void) {
        let previous = operation
        operation = Task {
            await previous?.value
            do {
                if !loaded { history = try await disk.load(); loaded = true; entries = history.entries }
                var next = history
                try change(&next)
                if next != history { try await disk.save(next); history = next; entries = next.entries }
                error = nil
            } catch HakoClipboardHistory.ClipboardError.tooLarge {
                error = "已复制到剪贴板；内容超过 256 KiB，未加入历史。"
            } catch {
                // Keep the existing file intact if reading/decoding fails.
                self.error = "无法读取或保存剪贴板历史，请重试；原记录未改动。"
            }
        }
    }
}
