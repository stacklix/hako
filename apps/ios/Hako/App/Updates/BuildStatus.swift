import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct BuildStatusClient {
    let repository: String
    let branch: String
    let workflow: String
    var session: URLSession = HTTPTransport.shared
    let token: String

    struct Run: Decodable, Identifiable, Sendable {
        let id: Int
        let runNumber: Int
        let runAttempt: Int
        let status: String
        let conclusion: String?
        let createdAt: Date
        var completedAt: Date?

        var isActive: Bool {
            conclusion == nil && ["queued", "in_progress", "waiting", "pending", "requested"].contains(status)
        }
    }
    struct Job: Decodable, Identifiable, Sendable {
        struct Step: Decodable, Sendable {
            let name: String
            let status: String
        }
        let id: Int
        let name: String
        let status: String
        let conclusion: String?
        let steps: [Step]?
        let completedAt: Date?

        var activeStep: String? {
            steps?.first { $0.status == "in_progress" }?.name
        }
    }
    struct Snapshot {
        let run: Run
        let jobs: [Job]
    }

    private func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        try Task.checkCancellation()
        let url = URL(string: "https://api.github.com/repos/\(repository)/" + path)!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await HTTPTransport.data(for: request, using: session, secrets: [token])
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            switch status {
            case 401:
                throw HakoError(message: "GitHub Token 无效或已过期，请在设置中更新并保存。")
            case 403, 404:
                throw HakoError(message: "无法读取构建状态（HTTP \(status)）。私有仓库需要 Token 可访问配置的仓库，并具有 Actions 读取权限；也可能遇到 API 限流，请稍后刷新。")
            case 429:
                throw HakoError(message: "GitHub 请求频率受限，请稍后刷新。")
            default:
                throw HakoError(message: "读取构建状态失败（HTTP \(status)），请稍后刷新。")
            }
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    func runs() async throws -> [Run] {
        struct Runs: Decodable { let workflowRuns: [Run] }
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "branch", value: branch), URLQueryItem(name: "per_page", value: "10")]
        let result = try await get("actions/workflows/\(workflow)/runs?" + query.percentEncodedQuery!, as: Runs.self)
        return result.workflowRuns
    }

    func jobs(for run: Run) async throws -> [Job] {
        struct Jobs: Decodable { let jobs: [Job] }
        var jobs: [Job] = [], page = 1
        while true {
            let result = try await get("actions/runs/\(run.id)/attempts/\(run.runAttempt)/jobs?per_page=100&page=\(page)", as: Jobs.self)
            jobs += result.jobs
            if result.jobs.count < 100 { return jobs }
            page += 1
        }
    }

    static func statusText(_ status: String, conclusion: String?) -> String {
        if let conclusion {
            switch conclusion {
            case "success": return "已完成"
            case "failure": return "失败"
            case "cancelled": return "已取消"
            case "skipped": return "已跳过"
            case "timed_out": return "超时"
            case "action_required": return "需要操作"
            case "neutral": return "已结束"
            default: return conclusion
            }
        }
        switch status {
        case "queued": return "排队中"
        case "in_progress": return "执行中"
        case "waiting", "pending", "requested": return "等待中"
        case "completed": return "已结束"
        default: return status
        }
    }
}
