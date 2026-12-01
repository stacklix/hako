import Foundation

struct WorkshopTakeoverPreview: Decodable, Identifiable {
    struct Process: Decodable { let id: Int; let name: String }
    struct Session: Decodable, Identifiable { let id: String; let title: String; let project: String }
    let id: String
    let threadId: String
    let expiresAt: Int64
    let process: Process
    let sessions: [Session]
}

struct WorkshopTakeoverResult: Decodable {
    let threadId: String
    let terminated: Bool
    let access: WorkshopThreadAccess
    let message: String
    var released: Bool { ["available", "workshop"].contains(access.state) }
}
