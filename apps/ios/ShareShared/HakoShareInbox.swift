import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum HakoShareDestination: String, Codable, CaseIterable, Sendable {
    case investment, workshop

    var title: String { self == .investment ? "记账助手" : "工坊会话" }
    var maximumImageCount: Int { self == .investment ? 9 : 3 }
}

struct HakoShareItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    var destination: HakoShareDestination
    let text: String
    let imageIDs: [UUID]

    func validate() throws {
        guard !imageIDs.isEmpty, imageIDs.count <= 9, Set(imageIDs).count == imageIDs.count,
              text.utf16.count <= 4_000 else { throw HakoShareError("分享内容无效，请重新分享截图。") }
    }
}

struct HakoSharedImage: Identifiable, Equatable, Sendable {
    let id: UUID
    let data: Data
}

struct HakoShareListing: Sendable {
    var items: [HakoShareItem] = []
    var unreadableIDs: [UUID] = []
}

struct HakoShareError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Each item is published as a complete directory. A process lock coordinates
/// quota checks, publication, consumption and deletion across the app/extension.
struct HakoShareInbox: Sendable {
    static let group = "group.me.stackli.hako"
    static let maximumImageBytes = 2_000_000
    static let maximumItems = 20
    static let maximumStorageBytes = 100_000_000
    let root: URL

    static func shared() throws -> Self {
        #if os(iOS)
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw HakoShareError("无法访问分享收件箱，请检查 Hako 和分享扩展的 App Group 配置。")
        }
        return Self(root: container.appendingPathComponent("ShareInbox", isDirectory: true))
        #else
        throw HakoShareError("分享收件箱需要 iOS App Group。")
        #endif
    }

    func save(images: [HakoSharedImage], text: String, destination: HakoShareDestination) throws -> HakoShareItem {
        guard images.count <= destination.maximumImageCount else {
            throw HakoShareError("\(destination.title)每条消息最多添加 \(destination.maximumImageCount) 张图片。")
        }
        let item = HakoShareItem(id: UUID(), createdAt: .now, destination: destination,
                                 text: text, imageIDs: images.map(\.id))
        try item.validate()
        try validateImages(images)
        return try locked {
            let directories = try itemDirectories()
            let bytes = try directories.reduce(0) { total, directory in
                try total + FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
                    .reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
            }
            guard directories.count < Self.maximumItems,
                  bytes + images.reduce(0, { $0 + $1.data.count }) <= Self.maximumStorageBytes else {
                throw HakoShareError("分享收件箱已满，请打开 Hako 处理已有截图后再分享。")
            }
            let staging = root.appendingPathComponent(".staging-" + item.id.uuidString.lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: staging) }
            for image in images { try write(image.data, to: imageURL(image.id, directory: staging)) }
            try write(JSONEncoder().encode(item), to: staging.appendingPathComponent("item.json"))
            try FileManager.default.moveItem(at: staging, to: directory(item.id))
            return item
        }
    }

    func items() throws -> [HakoShareItem] {
        try listing().items
    }

    func listing() throws -> HakoShareListing {
        try locked {
            var listing = HakoShareListing()
            for directory in try itemDirectories() {
                do { listing.items.append(try readItem(at: directory)) }
                catch { if let id = UUID(uuidString: directory.lastPathComponent) { listing.unreadableIDs.append(id) } }
            }
            listing.items.sort {
                $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt
            }
            return listing
        }
    }

    func images(for item: HakoShareItem) throws -> [HakoSharedImage] {
        try locked {
            let saved = try readItem(at: directory(item.id))
            guard saved == item else { throw HakoShareError("这条分享已发生变化，请重新打开收件箱。") }
            return try saved.imageIDs.map { id in
                let url = imageURL(id, directory: directory(item.id))
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
                guard values.isSymbolicLink != true, values.isRegularFile == true,
                      let size = values.fileSize, size > 0, size <= Self.maximumImageBytes else {
                    throw HakoShareError("分享图片损坏，请重新分享截图。")
                }
                let image = HakoSharedImage(id: id, data: try Data(contentsOf: url))
                try validateImages([image])
                return image
            }
        }
    }

    func setDestination(_ destination: HakoShareDestination, for item: HakoShareItem) throws {
        try locked {
            var saved = try readItem(at: directory(item.id))
            guard saved == item else { throw HakoShareError("这条分享已发生变化，请重新打开收件箱。") }
            saved.destination = destination
            try write(JSONEncoder().encode(saved), to: directory(item.id).appendingPathComponent("item.json"))
        }
    }

    func remove(_ id: UUID) throws {
        try locked {
            let url = directory(id)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            // Hide the consumed item atomically before removing its contents.
            let removed = root.appendingPathComponent(".removed-" + UUID().uuidString.lowercased(), isDirectory: true)
            try FileManager.default.moveItem(at: url, to: removed)
            try? FileManager.default.removeItem(at: removed)
        }
    }

    private func validateImages(_ images: [HakoSharedImage]) throws {
        guard images.allSatisfy({ !$0.data.isEmpty && $0.data.count <= Self.maximumImageBytes }) else {
            throw HakoShareError("图片无法读取或超过 2 MB，请重新分享截图。")
        }
    }

    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }
    private func imageURL(_ id: UUID, directory: URL) -> URL { directory.appendingPathComponent(id.uuidString.lowercased() + ".jpg") }

    private func itemDirectories() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .filter { url in
                guard UUID(uuidString: url.lastPathComponent) != nil else { return false }
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values.isDirectory == true && values.isSymbolicLink != true
            }
    }

    private func readItem(at directory: URL) throws -> HakoShareItem {
        let file = directory.appendingPathComponent("item.json")
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true,
              let size = values.fileSize, size <= 64_000 else { throw HakoShareError("无法读取这条分享，请重新分享截图。") }
        let item = try JSONDecoder().decode(HakoShareItem.self, from: Data(contentsOf: file))
        try item.validate()
        guard UUID(uuidString: directory.lastPathComponent) == item.id else { throw HakoShareError("分享标识无效。") }
        return item
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    func readRecord<Value: Decodable>(_ type: Value.Type, name: String, id: UUID) throws -> Value? {
        try locked {
            let url = directory(id).appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 40_000_000 else { throw HakoShareError("分享记录无效。") }
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        }
    }

    func writeRecord<Value: Encodable>(_ value: Value, name: String, id: UUID) throws {
        try locked {
            _ = try readItem(at: directory(id))
            try write(JSONEncoder().encode(value), to: directory(id).appendingPathComponent(name))
        }
    }

    func saveAssistantUpload(_ data: Data, for id: UUID) throws -> URL {
        try locked {
            _ = try readItem(at: directory(id))
            let url = directory(id).appendingPathComponent("assistant-upload-body.json")
            try write(data, to: url)
            return url
        }
    }

    func workshopCatalog(key: String) throws -> HakoShareCachedWorkshopCatalog? {
        try locked { try readWorkshopCatalog(at: workshopCatalogURL(key)) }
    }

    func saveWorkshopCatalog(_ value: HakoShareCachedWorkshopCatalog, key: String) throws {
        try locked {
            let url = try workshopCatalogURL(key)
            if let previous = try? readWorkshopCatalog(at: url), previous.savedAt > value.savedAt { return }
            let data = try JSONEncoder().encode(value)
            guard data.count <= 2_000_000 else { throw HakoShareError("工坊会话缓存过大。") }
            try write(data, to: url)
            // Connections can change; bound obsolete cache files independently
            // of the screenshot inbox quota.
            let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
                .filter { $0.lastPathComponent.hasPrefix(".catalog-") && $0.pathExtension == "json" }
                .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
                    ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            for old in files.dropFirst(20) { try? FileManager.default.removeItem(at: old) }
        }
    }

    private func workshopCatalogURL(_ key: String) throws -> URL {
        guard key.count == 64, key.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw HakoShareError("工坊缓存标识无效。") }
        return root.appendingPathComponent(".catalog-" + key + ".json")
    }

    private func readWorkshopCatalog(at url: URL) throws -> HakoShareCachedWorkshopCatalog? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 2_000_000 else {
            throw HakoShareError("工坊会话缓存无效。")
        }
        return try JSONDecoder().decode(HakoShareCachedWorkshopCatalog.self, from: Data(contentsOf: url))
    }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var directory = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        #if canImport(Darwin) || canImport(Glibc)
        let descriptor = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw HakoShareError("无法打开分享收件箱。") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw HakoShareError("分享收件箱正忙，请重试。") }
        defer { _ = flock(descriptor, LOCK_UN) }
        #endif
        // Only abandoned staging/removal directories can remain while the
        // exclusive process lock is held; interrupted writes must not leak storage.
        for child in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for prefix in [".staging-", ".removed-"] where child.lastPathComponent.hasPrefix(prefix) {
                if UUID(uuidString: String(child.lastPathComponent.dropFirst(prefix.count))) != nil {
                    try? FileManager.default.removeItem(at: child)
                }
            }
        }
        return try action()
    }
}
