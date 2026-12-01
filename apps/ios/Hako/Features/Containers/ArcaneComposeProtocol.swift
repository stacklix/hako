import Foundation

struct ArcaneComposeDeployOptions: Encodable, Equatable {
    let pullPolicy: String
    let forceRecreate = false
    let build = false
    let removeOrphans = false
    let recreateVolumes = false
    init(pull: Bool) { pullPolicy = pull ? "always" : "never" }
}

struct ArcaneComposeTarget: Identifiable {
    var id: String { project.id }
    let connectionID: String
    let agent: ArcaneEnvironment
    let project: ArcaneProjectDocument
    let container: ArcaneContainerDetails
    let affectedContainers: [String]
}

struct ArcaneComposePending: Codable, Identifiable {
    var id = UUID()
    let connectionID: String
    let agentID: String
    let agentName: String
    let projectID: String
    let projectName: String
    let containerID: String
    let containerName: String
    let pull: Bool
}

struct ArcaneComposeDeploymentResult: Equatable {
    enum Phase: Equatable { case deploying, succeeded, failed }
    let id: UUID
    let phase: Phase
    var message: String? = nil
}

enum ArcaneComposeResponse {
    private struct Terminal: Decodable { let done: Bool }
    static func confirm(_ data: Data) throws {
        let lines = data.split(separator: 10).filter { !$0.allSatisfy { $0 == 13 || $0 == 32 || $0 == 9 } }
        var finished = false
        for (index, line) in lines.enumerated() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if object["error"] != nil {
                // Server diagnostics may contain expanded environment values.
                throw ArcaneFailure(message: "Compose 部署失败，请在 Arcane 活动记录中核对具体原因；容器状态已刷新。")
            }
            if index == lines.count - 1, let terminal = try? JSONDecoder().decode(Terminal.self, from: Data(line)), terminal.done { finished = true }
        }
        guard finished else { throw ArcaneFailure(message: "未收到 Compose 部署完成确认，可能仍在服务端执行。请核对 Arcane 活动和容器状态，勿直接重复提交。", outcomeUnknown: true) }
    }
}

extension ArcaneClient {
    func composeTarget(_ agent: ArcaneEnvironment, container: ArcaneContainerDetails) async throws -> ArcaneComposeTarget {
        guard let name = container.project else { throw ArcaneFailure(message: "此容器没有关联 Compose 项目。") }
        let projects = try await projects(agent.id)
        let summary = try ArcaneProjectSummary.resolve(projects, name: name,
            workingDir: container.composeInfo?.workingDir ?? container.labels?["com.docker.compose.project.working_dir"])
        let project = try await projectDocument(agent.id, project: summary.id)
        guard project.name == name, project.isArchived != true, project.gitOpsManagedBy?.isEmpty != false else {
            throw ArcaneFailure(message: "项目名称不一致、已归档或由 Git 同步管理，请在 Arcane 中处理。")
        }
        let affected = try await containers(agent.id).filter { $0.project == name }.map(\.name).sorted()
        return ArcaneComposeTarget(connectionID: connection.id, agent: agent, project: project, container: container, affectedContainers: affected)
    }

    func deployCompose(_ target: ArcaneComposeTarget, pull: Bool) async throws {
        guard target.connectionID == connection.id else { throw ArcaneFailure(message: "Arcane 连接已改变，请重新确认部署目标。") }
        let latest = try await projectDocument(target.agent.id, project: target.project.id)
        guard latest.name == target.project.name, latest.isArchived != true, latest.gitOpsManagedBy?.isEmpty != false else {
            throw ArcaneFailure(message: "Compose 项目归属或管理状态已改变，尚未部署。")
        }
        try ArcaneComposeResponse.confirm(try await deployProject(target.agent.id, project: target.project.id,
            options: JSONEncoder().encode(ArcaneComposeDeployOptions(pull: pull))))
    }
}
