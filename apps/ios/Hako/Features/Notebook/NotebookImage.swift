import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

// Generated and clipped pictures share the notebook's immutable asset paths.
struct NotebookImage: Hashable, Sendable {
    let id: UUID
    let suffix: String
    var name: String { "ai-" + id.uuidString.lowercased() + "." + suffix }
    var path: String { "images/" + name }
    var mime: String { "image/" + (suffix == "jpg" ? "jpeg" : suffix) }
    var markdown: String { "![AI 生成图片](\(path))" }
    var html: String {
        #"<figure style="margin:1em 0"><img src="\#(path)" alt="AI 生成图片" style="display:block;width:100%;height:auto;border-radius:12px"></figure>"#
    }
    static let invalid = HakoError(message: "笔记配图缺失、已损坏或格式不支持。请检查图片后重新同步。")

    init(id: UUID, data: Data) throws {
        self.id = id
        guard data.count <= 18_000_000 else { throw Self.invalid }
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { suffix = "png" }
        else if data.starts(with: [255, 216, 255]) { suffix = "jpg" }
        else if data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WEBP".utf8) { suffix = "webp" }
        else { throw Self.invalid }
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16_000_000 / height else { throw Self.invalid }
        #endif
    }

    init?(path: String) {
        guard let match = path.wholeMatch(of: #/images/ai-([a-f0-9-]{36})\.(png|jpg|webp)/#),
              let uuid = UUID(uuidString: String(match.1)) else { return nil }
        id = uuid
        suffix = String(match.2)
        guard self.path == path else { return nil }
    }

    static func markdownLine(_ text: String) -> Self? {
        guard let match = text.wholeMatch(of: #/!\[[^\]\n]*\]\((images/ai-[^)\s]+)\)/#) else { return nil }
        return Self(path: String(match.1))
    }

    static func htmlPaths(_ source: String) -> Set<Self> {
        Set(source.matches(of: #/(?i)<img\b[^>]*?\ssrc\s*=\s*["'](images/ai-[^"']+)["']/#)
            .compactMap { Self(path: String($0.1)) })
    }
}

extension NotebookText {
    var images: Set<NotebookImage> {
        if let html { return NotebookImage.htmlPaths(html) }
        guard body.contains("images/ai-") else { return [] }
        return Set(NotebookMarkdown(body).blocks(title: title).compactMap {
            if case .image(let image) = $0 { return image }
            return nil
        })
    }

    func appending(_ image: NotebookImage) throws -> Self {
        guard !images.contains(image) else { throw HakoError(message: "这篇笔记中已有该图片。") }
        if let html { return try .rich(title: title, source: html + "\n" + image.html) }
        let updated = Self(title: title, body: body + (body.isEmpty ? "" : "\n\n") + image.markdown)
        guard updated.images.contains(image) else { throw HakoError(message: "请先闭合笔记中的代码块，再插入图片。") }
        return updated
    }
}

extension NotebookPhotos {
    private func assetURL(_ image: NotebookImage) -> URL {
        notebook.deletingPathExtension().appending(path: image.path)
    }

    func hasAsset(_ image: NotebookImage) -> Bool {
        FileManager.default.fileExists(atPath: assetURL(image).path)
    }

    func removeDraftAsset(_ image: NotebookImage) {
        try? FileManager.default.removeItem(at: assetURL(image))
    }

    func readAsset(_ image: NotebookImage) throws -> Data {
        let data = try Data(contentsOf: assetURL(image), options: .mappedIfSafe)
        guard try NotebookImage(id: image.id, data: data) == image else { throw NotebookImage.invalid }
        return data
    }

    func saveAsset(_ image: NotebookImage, data: Data) throws {
        guard try NotebookImage(id: image.id, data: data) == image else { throw NotebookImage.invalid }
        let url = assetURL(image)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}

extension NotebookBook {
    // Keep the paid result in chat even if the note changed while the request was in flight.
    mutating func completeDrawing(_ id: UUID, data: Data, photos: NotebookPhotos) throws -> Bool {
        try finishDrawing(id)
        guard let index = messages.firstIndex(where: { $0.id == id }),
              let target = messages[index].drawing?.destination else { return false }
        do {
            guard pages[target.id]?.revision == target.revision else { throw Self.stale }
            let image = try NotebookImage(id: id, data: data)
            try photos.saveAsset(image, data: data)
            try insertImage(image, into: target.id, revision: target.revision, newTitle: target.title, format: target.format)
            return true
        } catch {
            messages[index].reply = "图片已生成，未插入笔记。" + error.localizedDescription
            return false
        }
    }

    mutating func insertImage(_ image: NotebookImage, into id: UUID, revision: UUID?,
                              newTitle: String, format: NotebookContentFormat) throws {
        guard let i = messages.firstIndex(where: { $0.id == image.id && $0.drawing?.status == .complete }),
              pages[id]?.revision == revision else { throw Self.stale }
        let text: NotebookText
        if let page = pages[id] {
            guard let existing = page.content else { throw Self.stale }
            text = try existing.appending(image)
        } else if format == .html {
            text = try .generatedRich(title: newTitle.notebookTrimmed, source: image.html)
        } else {
            text = NotebookText(title: newTitle.notebookTrimmed, body: image.markdown)
        }
        try write(id, revision: revision, text: text, source: .image, message: image.id)
        messages[i].pageID = id
        messages[i].reply = "已生成图片并插入《\(text.title)》。"
    }
}
