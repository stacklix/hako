import Foundation

enum HakoStorageArea: String, CaseIterable, Hashable, Sendable {
    case support, caches, documents
    var title: String {
        switch self { case .support: "应用支持数据"; case .caches: "缓存目录"; case .documents: "文稿目录" }
    }
    var directory: FileManager.SearchPathDirectory {
        switch self { case .support: .applicationSupportDirectory; case .caches: .cachesDirectory; case .documents: .documentDirectory }
    }
}

enum HakoStorageUsage: String, CaseIterable, Hashable, Sendable {
    case active, retired, unknown
    var title: String {
        switch self { case .active: "已登记用途"; case .retired: "功能已停用"; case .unknown: "用途待确认" }
    }
}

struct HakoStorageRoot: Sendable {
    let area: HakoStorageArea
    let url: URL?
}

struct HakoStorageRule: Sendable {
    let area: HakoStorageArea
    let path: String
    let title: String
    let purpose: String
    let usage: HakoStorageUsage
    func matches(_ value: String) -> Bool { value == path || value.hasPrefix(path + "/") }
}

struct HakoStorageEntry: Identifiable, Sendable {
    let id: String
    let area: HakoStorageArea
    let path: String
    let title: String
    let purpose: String
    let usage: HakoStorageUsage
    var bytes: Int64 = 0
    var files = 0
    var modifiedAt: Date?
    var incomplete = false
}

struct HakoStorageReport: Sendable {
    let entries: [HakoStorageEntry]
    let issues: [String]
    let scannedAt: Date
    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }
}

/// Reads file metadata only. It never opens file contents, creates directories,
/// deletes data, or treats a modification date as evidence of recent use.
enum HakoStorageInspection {
    static var appRoots: [HakoStorageRoot] {
        HakoStorageArea.allCases.map {
            HakoStorageRoot(area: $0, url: FileManager.default.urls(for: $0.directory, in: .userDomainMask).first)
        }
    }

    // Explicit path ownership in the current app; unregistered paths stay unknown.
    // Paths are component-boundary matches, so Clipboard-old is not Clipboard.
    static let rules: [HakoStorageRule] = [
        .init(area: .support, path: "Clipboard", title: "旧剪贴板历史", purpose: "剪贴板历史功能已移除，当前版本不再读取或写入此目录。", usage: .retired),
        .init(area: .support, path: "CaddyDrafts", title: "Caddy 配置草稿", purpose: "保存尚未应用的配置与结果待核对的草稿。", usage: .active),
        .init(area: .support, path: "CodeWorkshop", title: "工坊会话数据", purpose: "保存会话列表、消息及草稿，属于功能数据。", usage: .active),
        .init(area: .support, path: "WorkshopCommands", title: "工坊快捷提示词", purpose: "保存自定义提示词，属于用户配置。", usage: .active),
        .init(area: .support, path: "Notebook", title: "AI 笔记本", purpose: "保存笔记正文、修改历史、对话及同步状态。", usage: .active),
        .init(area: .support, path: "QinglongAssistant", title: "旧青龙助手会话", purpose: "已停用功能的历史数据，可自行清理。", usage: .retired),
        .init(area: .support, path: "FinanceDataAssistant", title: "数据助手会话", purpose: "保存数据查询对话、工具结果和输入草稿。", usage: .active),
        .init(area: .support, path: "VictoriaLogsAssistant", title: "日志助手会话", purpose: "保存助手消息、查询证据、工具调用与输入草稿。", usage: .active),
        .init(area: .support, path: "InvestmentAgent", title: "投资助手会话", purpose: "保存助手会话及附件引用。", usage: .active),
        .init(area: .support, path: "Hako/InvestmentCache", title: "投资行情缓存", purpose: "供投资页面恢复已加载的行情与数据。", usage: .active),
        .init(area: .support, path: "Hako/DeviceGit", title: "设备 Git 状态缓存", purpose: "供设备 Git 页面恢复已读取的状态。", usage: .active),
        .init(area: .support, path: "Hako/MarketAPIUsageResults.json", title: "行情 API 调用统计", purpose: "保存调用统计与错误信息。", usage: .active),
        .init(area: .support, path: "Hako/Sports", title: "运动数据", purpose: "保存运动功能的本机数据。", usage: .active),
        .init(area: .support, path: "ShortcutHistory", title: "快捷指令执行历史", purpose: "保存执行状态和日志，供查看与重试使用。", usage: .active),
        .init(area: .support, path: "HakoLogs", title: "日志与诊断", purpose: "保存应用日志、卡顿与崩溃诊断。", usage: .active),
        .init(area: .caches, path: "CodeWorkshop/session-images", title: "工坊图片缓存", purpose: "供会话显示已下载的图片。", usage: .active),
        .init(area: .caches, path: "frp-connection-timings.json", title: "FRP 连接统计", purpose: "保存近期代理连接的统计信息。", usage: .active)
    ]

    static func scan(roots: [HakoStorageRoot], rules: [HakoStorageRule] = rules) throws -> HakoStorageReport {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var entries: [String: HakoStorageEntry] = [:]
        var issues: [String] = []
        let orderedRules = rules.sorted { $0.path.count > $1.path.count }
        for root in roots {
            try Task.checkCancellation()
            guard let base = root.url?.standardizedFileURL else { issues.append("无法定位" + root.area.title); continue }
            do {
                let isLink = try base.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
                guard !isLink, try base.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                    issues.append(root.area.title + "不是可扫描的普通目录"); continue
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile { continue }
            catch { issues.append("无法读取" + root.area.title); continue }
            var failures = 0
            guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [], errorHandler: { _, _ in
                failures += 1; return true
            }) else { issues.append("无法扫描" + root.area.title); continue }
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                let relative = Array(url.standardizedFileURL.pathComponents.dropFirst(base.pathComponents.count)).joined(separator: "/")
                guard !relative.isEmpty else { continue }
                let rule = orderedRules.first { $0.area == root.area && $0.matches(relative) }
                let path = rule?.path ?? String(relative.split(separator: "/").first ?? "")
                let id = root.area.rawValue + "/" + path
                do {
                    var entry = entries[id] ?? HakoStorageEntry(id: id, area: root.area, path: path,
                        title: rule?.title ?? path, purpose: rule?.purpose ?? "当前未登记此路径的用途，不能据此判断是否仍在使用。", usage: rule?.usage ?? .unknown)
                    if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                        // The enumerator never follows symbolic links. Calling
                        // skipDescendants on a link can skip a real sibling directory.
                        entry.incomplete = true
                        entries[id] = entry; continue
                    }
                    let values = try url.resourceValues(forKeys: keys)
                    if values.isDirectory == true && rule == nil { continue }
                    if values.isRegularFile == true {
                        entry.bytes += Int64(max(0, values.fileSize ?? 0)); entry.files += 1
                    }
                    if let date = values.contentModificationDate { entry.modifiedAt = max(entry.modifiedAt ?? date, date) }
                    entries[id] = entry
                } catch { failures += 1 }
            }
            if failures > 0 { issues.append(root.area.title + "有 \(failures) 项无法读取，统计可能不完整。") }
        }
        return HakoStorageReport(entries: entries.values.sorted { $0.id < $1.id }, issues: issues, scannedAt: .now)
    }
}
