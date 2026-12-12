import Foundation

enum BuildCenterSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case service, github
    var id: String { rawValue }
}

struct BuildCenterGitHubWorkflow: Identifiable, Sendable {
    let name: String
    let file: String
    var id: String { file }
}

enum BuildServiceToken {
    static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validationMessage(_ value: String) -> String? {
        normalized(value).contains(where: { $0.isWhitespace || $0.isNewline })
            ? "构建服务 Token 中间不能包含空格或换行，请检查粘贴的内容。" : nil
    }
}

struct BuildServiceConnection: Codable, Hashable, Sendable {
    var name = ""
    var publicPath: String?
    var localURL = ""
    var triggerPath: String?

    var isEmpty: Bool { [name, publicPath ?? "", localURL, triggerPath ?? ""].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    var isConfigured: Bool { !isEmpty && validationMessage == nil }
    var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "构建服务" : name }

    var validationMessage: String? {
        if let message = recordValidationMessage { return message }
        if servicePath.isEmpty { return "请填写公网服务路径。" }
        return nil
    }

    var recordValidationMessage: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写服务显示名称。" }
        if !servicePath.isEmpty && !Self.validPublicPath(servicePath) { return "公网服务路径须以单个 / 开头，不包含域名、参数、片段或相对目录。" }
        if !localURL.isEmpty && Self.webURL(localURL, allowHTTP: true) == nil { return "局域网服务地址须为有效的 HTTP 或 HTTPS 地址。" }
        if let triggerPath, !triggerPath.isEmpty,
           !Self.validPublicPath(triggerPath) { return "构建触发路径须以单个 / 开头，不包含域名、参数、片段或相对目录。" }
        return nil
    }

    var buildTriggerURL: URL? { Self.publicURL(path: triggerPath ?? "", directory: false) }

    var servicePath: String { publicPath ?? "" }
    var publicBaseURL: URL? { Self.publicURL(path: servicePath, directory: true) }

    private static func publicURL(path: String, directory: Bool) -> URL? {
        guard validPublicPath(path), let selected = try? HakoRouteTokens.publicURL() else { return nil }
        return selected.appendingPathComponent(String(path.dropFirst()), isDirectory: directory)
    }

    static func validPublicPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.contains(where: { $0.isWhitespace || $0.isNewline }),
              !path.contains("\\"), !path.contains("%"),
              let parts = URLComponents(string: path), parts.scheme == nil, parts.host == nil,
              parts.query == nil, parts.fragment == nil,
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return false }
        return true
    }

    static func webURL(_ text: String, allowHTTP: Bool = false) -> URL? {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let host = parts.host, !host.isEmpty,
              let scheme = parts.scheme?.lowercased(), scheme == "https" || (allowHTTP && scheme == "http"),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        parts.scheme = scheme; parts.host = host.lowercased()
        return parts.url
    }

    func appURL(_ identifier: String, local: Bool = false, publicBase: URL? = nil) -> URL? {
        guard isConfigured, BuildCenterApplication.matches(identifier, "[a-z0-9]+(?:-[a-z0-9]+)*"),
              let base = local ? Self.webURL(localURL, allowHTTP: true) : (publicBase ?? publicBaseURL) else { return nil }
        return base.appendingPathComponent(identifier, isDirectory: true)
    }
}

struct BuildCenterApplication: Codable, Hashable, Identifiable, Sendable {
    static let maximumIconBytes = 4096
    var id = UUID().uuidString
    var name = ""
    var bundleID = ""
    var iconData: Data?
    var serviceEnabled = true
    var serviceAppID = ""
    var githubEnabled = false
    var githubRepository = ""
    var githubBranch = "master"
    var githubWorkflow = "ios.yml"
    var githubReleaseURL = ""

    static let builtinID = "hako"
    static var hako: Self {
        var app = Self()
        app.id = builtinID; app.name = "Hako"; app.bundleID = "me.stackli.hako"; app.serviceAppID = "hako"
        app.githubEnabled = true; app.githubRepository = "stacklix/hako"
        app.githubReleaseURL = "https://stacklix.github.io/hako/"
        return app
    }
    var isBuiltin: Bool { id == Self.builtinID }
    var githubWorkflows: [BuildCenterGitHubWorkflow] {
        if isBuiltin {
            return [.init(name: "Hako", file: "ios.yml"), .init(name: "Sora", file: "server.yml"),
                    .init(name: "Kage", file: "windows.yml"), .init(name: "Nami", file: "android.yml")]
        }
        return [.init(name: name, file: githubWorkflow)]
    }
    var sources: [BuildCenterSource] { BuildCenterSource.allCases.filter { $0 == .service ? serviceEnabled : githubEnabled } }
    func releaseURL(_ source: BuildCenterSource, connection: BuildServiceConnection) -> URL? {
        source == .service ? connection.appURL(serviceAppID) : BuildServiceConnection.webURL(githubReleaseURL)
    }
    var workflowURL: URL? {
        URL(string: "https://github.com/\(githubRepository)/actions/workflows/\(githubWorkflow)")
    }
    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
    }
    var validationMessage: String? {
        if let iconData, iconData.count > Self.maximumIconBytes { return "应用图标过大，请重新选择图片。" }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写应用名称。" }
        if !Self.matches(bundleID, #"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#) { return "请填写有效的 Bundle ID。" }
        if sources.isEmpty { return "请至少启用一种构建来源。" }
        if serviceEnabled && !Self.matches(serviceAppID, "[a-z0-9]+(?:-[a-z0-9]+)*") { return "应用标识只能包含小写字母、数字和连字符。" }
        if githubEnabled {
            if !Self.matches(githubRepository, "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+") { return "GitHub 仓库格式为 owner/repository。" }
            if githubBranch.isEmpty || githubBranch.contains(where: { $0.isWhitespace || $0.isNewline }) { return "请填写有效分支。" }
            if !Self.matches(githubWorkflow, "[A-Za-z0-9_.-]+\\.ya?ml") { return "请填写工作流文件名，例如 ios.yml。" }
            if !githubReleaseURL.isEmpty && BuildServiceConnection.webURL(githubReleaseURL) == nil { return "发布页须为有效的 HTTPS 地址。" }
        }
        return nil
    }
}

struct BuildCenterConfiguration: Codable, Hashable, Sendable {
    static let storageKey = "hako.buildCenter.configuration"
    var connection = BuildServiceConnection()
    var applications: [BuildCenterApplication] = []
    var validationMessage: String? {
        if !connection.isEmpty, let message = connection.recordValidationMessage { return message }
        if applications.contains(where: { $0.isBuiltin || UUID(uuidString: $0.id) == nil }) { return "Hako 为内置应用，无需添加或编辑。" }
        if Set(applications.map(\.id)).count != applications.count { return "应用标识重复。" }
        let bundles = applications.map(\.bundleID) + [BuildCenterApplication.hako.bundleID]
        if Set(bundles).count != bundles.count { return "已添加相同 Bundle ID 的应用。" }
        let serviceIDs = applications.filter(\.serviceEnabled).map(\.serviceAppID) + [BuildCenterApplication.hako.serviceAppID]
        if Set(serviceIDs).count != serviceIDs.count { return "已添加相同构建服务应用标识的应用。" }
        return applications.compactMap(\.validationMessage).first
    }
}

struct BuildCenterNotice: Hashable, Identifiable, Sendable {
    let appID: String
    let taskID: String
    let name: String
    let bundleID: String
    var id: String { appID + "/" + taskID }

    init?(_ info: [AnyHashable: Any]) {
        guard let app = info["appId"] as? String, BuildCenterApplication.matches(app, "[a-z0-9]+(?:-[a-z0-9]+)*"),
              let task = info["taskId"] as? String, BuildCenterApplication.matches(task, "[0-9a-f]{32}") else { return nil }
        appID = app; taskID = task
        name = info["appName"] as? String ?? app
        bundleID = info["bundleId"] as? String ?? ""
    }
    var application: BuildCenterApplication {
        var app = BuildCenterApplication()
        app.name = name; app.bundleID = bundleID; app.serviceAppID = appID
        return app
    }
}
