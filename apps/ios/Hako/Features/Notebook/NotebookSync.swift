import Foundation

// Only the metadata at the start of a note identifies it. The title and path can change.
enum NotebookNoteFile {
    static func canImport(_ name: String, format: NotebookContentFormat) -> Bool {
        let name = NotebookFolder.leaf(name)
        let stem = String(name.dropLast(format.suffix.count))
        guard !stem.isEmpty, UUID(uuidString: stem) == nil, !name.hasPrefix(".") else { return false }
        let documents = ["readme", "license", "contributing", "changelog", "security", "code_of_conduct",
                         "support", "authors", "notice", "agents", "说明", "仓库说明"]
        return !documents.contains(String(stem.lowercased().prefix { $0 != "." }))
    }

    // Preserve user-authored files. Insert metadata after front matter or the HTML opening tags.
    private static func metadataStart(_ text: String, format: NotebookContentFormat) -> String.Index {
        if format == .markdown {
            return text.prefixMatch(of: #/(?s)\u{FEFF}?(?:---\h*\R.*?\R(?:---|\.\.\.)\h*\R)?/#)!.range.upperBound
        }
        if text.hasPrefix(NotebookText.htmlPrefix) {
            return text.index(text.startIndex, offsetBy: NotebookText.htmlPrefix.count)
        }
        return text.prefixMatch(of: #/(?i)\u{FEFF}?\s*(?:<!doctype\s+html[^>]*>\s*)?(?:<html\b[^>]*>\s*)?(?:<head\b[^>]*>\s*)?/#)!.range.upperBound
    }

    static func encode(_ text: String, id: UUID, format: NotebookContentFormat) -> String {
        let key = id.uuidString.lowercased()
        let tag = format == .markdown ? "<!-- note-id: \(key) -->\n" : "<meta name=\"note-id\" content=\"\(key)\">\n"
        var result = format == .html && text == NotebookPage.removed ? NotebookText.htmlPrefix + text : text
        let start = metadataStart(result, format: format)
        result.insert(contentsOf: tag, at: start)
        return result
    }

    static func decode(_ raw: String, format: NotebookContentFormat) throws -> (id: UUID, text: String)? {
        let html = format == .html
        let start = metadataStart(raw, format: format)
        let prefix = html ? "<meta name=\"note-id\" content=\"" : "<!-- note-id: "
        guard raw[start...].hasPrefix(prefix) else {
            if raw[start...].hasPrefix(html ? "<meta name=\"note-id\"" : "<!-- note-id:") {
                throw HakoError(message: "笔记文件的 ID 元数据无效，已停止同步。")
            }
            return nil
        }
        let tail = raw[start...].dropFirst(prefix.count)
        let suffix = html ? "\">" : " -->"
        guard let id = UUID(uuidString: String(tail.prefix(36))), tail.dropFirst(36).hasPrefix(suffix) else {
            throw HakoError(message: "笔记文件的 ID 元数据无效，已停止同步。")
        }
        var body = tail.dropFirst(36 + suffix.count)
        if body.first?.isNewline == true { body = body.dropFirst() }
        let text = String(raw[..<start]) + body
        return (id, html && text == NotebookText.htmlPrefix + NotebookPage.removed ? NotebookPage.removed : text)
    }

    static func content(_ raw: String, format: NotebookContentFormat, filename: String) throws -> NotebookText {
        let fallback = String(NotebookFolder.leaf(filename).dropLast(format.suffix.count))
        let source = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if format == .html {
            if let generated = try? NotebookText.readHTML(source) { return generated }
            let heading = source.firstMatch(of: #/(?is)<h1\b[^>]*>(.*?)<\/h1\s*>/#)?.1
                ?? source.firstMatch(of: #/(?is)<title\b[^>]*>(.*?)<\/title\s*>/#)?.1
            let title = heading.map { AssistantHTML.streamingText("<p>" + $0 + "</p>").split(whereSeparator: \.isNewline).joined(separator: " ") } ?? ""
            let html = source.contains(#/<[a-zA-Z][^>]*>/#) ? source : "<pre>" + source
                .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") + "</pre>"
            return try NotebookText.rich(title: title.isEmpty ? fallback : title, source: html)
        }
        let start = metadataStart(source, format: format)
        var body = source
        var title = fallback
        if let heading = source[start...].prefixMatch(of: #/#\h+([^\n]+)(?:\n\n?|\z)/#),
           !heading.1.trimmingCharacters(in: .whitespaces).isEmpty {
            title = String(heading.1)
            body.removeSubrange(heading.range)
        }
        if body.hasSuffix("\n") { body.removeLast() }
        return NotebookText(title: title, body: body)
    }

    static func filename(for page: NotebookPage, occupied: Set<String>) throws -> String {
        guard let content = page.content else {
            guard let name = page.remoteFilename else { throw NotebookBook.stale }
            return name
        }
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let cleaned = content.title.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        let token = page.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        func candidate(_ count: Int) -> String {
            let suffix = (count == 0 ? "" : "-" + String(token.prefix(count))) + content.format.suffix
            var base = ""
            for character in cleaned {
                guard base.utf8.count + character.utf8.count + suffix.utf8.count <= 255 else { break }
                base.append(character)
            }
            return (base.isEmpty ? "未命名" : base) + suffix
        }
        for length in [0, 8, 12, 16, 32] {
            let name = NotebookFolder.join(page.folder, candidate(length))
            if !occupied.contains(name.lowercased()) { return name }
        }
        throw HakoError(message: "笔记文件名冲突，请修改标题后重试。")
    }
}

struct NotebookSync {
    static let writingGuideName = "AGENTS.md"
    let repository: any GitHubRemoteRepository
    let directory: String
    var excludedFolders: Set<String> = []
    var photos: NotebookPhotos? = nil
    var memory: String = NotebookMemoryFile.empty
    var isCurrent: @MainActor () -> Bool = { true }

    // Retry a complete pass so an unacknowledged commit is read back before another write.
    @MainActor static func withRetries(
        isCurrent: () -> Bool,
        wait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        operation: @MainActor () async throws -> Void
    ) async throws {
        var failures = 0
        while true {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            do {
                try await operation()
                return
            } catch {
                guard !(error is CancellationError), !Task.isCancelled, isCurrent() else { throw CancellationError() }
                failures += 1
                guard failures < 5 else { throw error }
                try await wait(.seconds(1 << (failures - 1)))
            }
        }
    }

    static func normalizedDirectory(_ input: String) -> String? {
        let value = input.notebookTrimmed
        if value == "/" { return "/" }
        let path = value.hasPrefix("/") ? String(value.dropFirst()) : value
        guard !path.isEmpty, path == path.notebookTrimmed, !path.contains("\\"),
              !path.contains(where: \.isNewline),
              path.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              path.components(separatedBy: "/").allSatisfy({
                  !$0.notebookTrimmed.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
              }) else { return nil }
        return path
    }

    private func checkPrivacy() async throws {
        try Task.checkCancellation()
        guard await isCurrent(), repository.configuredOption?.isPrivate == true,
              try await repository.remoteIsPrivate(), await isCurrent() else {
            throw HakoError(message: "笔记本只能同步到私有仓库。请在设置中重新选库。")
        }
        try Task.checkCancellation()
    }

    // The guide belongs to the branch, not to an individual notebook or its folders.
    func writingGuide() async throws -> String? {
        try await checkPrivacy()
        let root = try await repository.listFiles(in: "/")
        try Task.checkCancellation()
        guard await isCurrent() else { throw NotebookBook.stale }
        guard let entry = root.entries.first(where: { $0.name == Self.writingGuideName }) else { return nil }
        guard entry.kind == "blob" else { throw HakoError(message: "仓库根目录的 AGENTS.md 不是文件。") }
        let file = try await repository.readFile(at: Self.writingGuideName, revision: root.head)
        try Task.checkCancellation()
        guard await isCurrent() else { throw NotebookBook.stale }
        guard file.head == root.head, let text = file.text else {
            throw HakoError(message: "无法读取当前分支的 AGENTS.md，请重试。")
        }
        return text.notebookTrimmed.isEmpty ? nil : text
    }

    // Only images referenced by a live note are eligible. Never enumerate conversation files.
    private func imageAdditions(_ book: NotebookBook, prefix: String, head: String) async throws -> [String: Data] {
        var needed = Set<NotebookImage>()
        var changed = Set<NotebookImage>()
        for page in book.pages.values where !page.localCopy {
            guard let text = page.content else { continue }
            let images = text.images
            needed.formUnion(images)
            if page.dirty { changed.formUnion(images) }
        }
        guard !needed.isEmpty else { return [:] }
        try await checkPrivacy()
        let folder = try await repository.listFiles(in: prefix + "images")
        guard folder.head == head else { throw HakoError(message: "仓库有更新，请重新同步。") }
        let existing = Set(folder.entries.filter { $0.kind == "blob" }.map(\.name))
        let occupied = Set(folder.entries.map(\.name))
        var additions = [String: Data]()
        for image in needed.sorted(by: { $0.name < $1.name }) {
            guard let photos else { throw NotebookImage.invalid }
            try Task.checkCancellation()
            let path = prefix + image.path
            if existing.contains(image.name) {
                if photos.hasAsset(image) { continue }
                try await checkPrivacy()
                let data = try await repository.readData(at: path, revision: head)
                guard await isCurrent() else { throw NotebookBook.stale }
                try photos.saveAsset(image, data: data)
            } else {
                guard !occupied.contains(image.name), changed.contains(image), photos.hasAsset(image)
                else { throw NotebookImage.invalid }
                additions[path] = try photos.readAsset(image)
            }
        }
        return additions
    }

    private struct Inventory {
        var files = Set<String>()
        var directories = Set<String>()
        var occupied = Set<String>()
        var markers = Set<String>()
        var notes: [(String, NotebookContentFormat)] = []
    }

    private func inventory(_ root: GitHubDirectorySnapshot, prefix: String) async throws -> Inventory {
        var result = Inventory()
        var queue = [""]
        while let folder = queue.popLast() {
            let listing: GitHubDirectorySnapshot
            if folder.isEmpty { listing = root }
            else {
                try await checkPrivacy()
                listing = try await repository.listFiles(in: prefix + folder)
                guard listing.head == root.head else { throw HakoError(message: "仓库有更新，请重新同步。") }
            }
            for entry in listing.entries {
                let leaf = entry.name
                guard !leaf.isEmpty, !leaf.contains("/"), !leaf.contains("\\"), leaf != ".", leaf != ".." else { throw Self.invalid }
                let path = NotebookFolder.join(folder, leaf)
                guard result.occupied.insert(path).inserted else { throw Self.invalid }
                if entry.kind == "tree", NotebookFolder.validName(leaf), !excludedFolders.contains(path) {
                    result.directories.insert(path)
                    queue.append(path)
                }
                guard entry.kind == "blob" else { continue }
                result.files.insert(path)
                if leaf == NotebookFolder.marker, !folder.isEmpty {
                    try await checkPrivacy()
                    let marker = try await repository.readFile(at: prefix + path, revision: root.head)
                    if marker.text == NotebookFolder.signature { result.markers.insert(folder) }
                }
                guard !leaf.hasPrefix("."), leaf != Self.writingGuideName,
                      leaf.lowercased() != NotebookMemoryFile.name.lowercased(),
                      let format = NotebookContentFormat.allCases.first(where: { leaf.lowercased().hasSuffix($0.suffix) })
                else { continue }
                result.notes.append((path, format))
            }
        }
        return result
    }

    func run(_ original: NotebookBook) async throws -> (NotebookBook, Int) {
        guard let directory = Self.normalizedDirectory(directory) else { throw HakoError(message: "笔记目录无效。") }
        let prefix = directory == "/" ? "" : directory + "/"
        try await checkPrivacy()
        let listing = try await repository.listFiles(in: directory)
        var book = original
        var conflicts = 0
        let memoryPath = prefix + NotebookMemoryFile.name
        var remoteMemory: String?
        if let entry = listing.entries.first(where: { $0.name == NotebookMemoryFile.name }) {
            guard entry.kind == "blob" else { throw Self.invalid }
            if listing.head == original.head, let previous = original.syncedMemory {
                remoteMemory = previous
            } else {
                try await checkPrivacy()
                let snapshot = try await repository.readFile(at: memoryPath, revision: listing.head)
                guard let raw = snapshot.text else { throw Self.invalid }
                remoteMemory = raw
            }
        }
        let mergedMemory = try NotebookMemoryFile.merge(local: memory, remote: remoteMemory, baseline: original.syncedMemory)
        let unseenYear = original.todos.years.contains { original.todos.synced[$0] == nil }
        let unseenFolder = original.todos.synced.isEmpty && listing.entries.contains { $0.name == "todos" }
        let mapped = Dictionary(grouping: original.pages.values, by: \.remoteFilename)
        let tree = try await inventory(listing, prefix: prefix)
        let baseline = original.syncedMarkers ?? []
        let local = original.folderMarkers ?? []
        let markers = tree.markers.subtracting(baseline.subtracting(local)).union(local.subtracting(baseline))
        book.folderMarkers = markers
        book.syncedMarkers = markers
        func canImport(_ name: String, _ format: NotebookContentFormat) -> Bool {
            // Never rewrite unmarked documents found in an unrelated subtree.
            let folder = NotebookFolder.parent(name)
            return (folder.isEmpty || tree.markers.contains(folder) || mapped[name] != nil)
                && NotebookNoteFile.canImport(name, format: format)
        }
        let unseenNotes = tree.notes.contains { name, _ in mapped[name] == nil && !NotebookFolder.parent(name).isEmpty }
            || tree.notes.contains { name, format in mapped[name] == nil && canImport(name, format) }
        var imported = [UUID: Data]()
        if listing.head != original.head || unseenYear || unseenFolder || unseenNotes {
            var found = Set<UUID>()
            for (name, format) in tree.notes {
                try await checkPrivacy()
                let snapshot = try await repository.readFile(at: prefix + name, revision: listing.head)
                guard let raw = snapshot.text else { throw Self.invalid }
                let note: (id: UUID, text: String)
                if let decoded = try NotebookNoteFile.decode(raw, format: format) {
                    note = decoded
                } else {
                    guard canImport(name, format), raw != NotebookPage.removed else { continue }
                    guard (mapped[name]?.count ?? 0) <= 1 else { throw Self.invalid }
                    let id = mapped[name]?.first?.id ?? UUID()
                    note = (id, raw)
                    imported[id] = Data(NotebookNoteFile.encode(raw, id: id, format: format).utf8)
                }
                guard found.insert(note.id).inserted,
                      book.pages[note.id]?.format == nil || book.pages[note.id]?.format == format else { throw Self.invalid }
                if let previous = original.pages[note.id], previous.needsMove,
                   previous.remoteFilename != nil, previous.remoteFolder != NotebookFolder.parent(name),
                   previous.folder != NotebookFolder.parent(name) {
                    throw HakoError(message: "同一篇笔记在两端移到了不同文件夹，请核对仓库位置后再移动。")
                }
                try merge(note.text, id: note.id, format: format, filename: name, book: &book, conflicts: &conflicts)
                if book.pages[note.id]?.remoteFilename != name {
                    let title = book.pages[note.id]?.content?.title
                    book.pages[note.id]?.filenameTitle = title
                    book.pages[note.id]?.remoteFilename = name
                }
            }
            for page in original.pages.values where page.remoteFilename != nil && !found.contains(page.id) {
                // A file removed outside Hako must not be silently recreated or erase the local copy.
                if page.content != nil {
                    conflicts += 1
                    book.pages[page.id]?.localCopy = true
                    book.pages[page.id]?.pendingFolder = page.folder
                }
                book.pages[page.id]?.remoteText = nil
                book.pages[page.id]?.remoteFilename = nil
                book.pages[page.id]?.filenameTitle = nil
            }
            try await checkPrivacy()
            let folder = try await repository.listFiles(in: prefix + "todos")
            guard folder.head == listing.head else { throw HakoError(message: "仓库有更新，请重新同步。") }
            var years = Set<String>()
            for entry in folder.entries {
                let year = String(entry.name.prefix(4))
                guard entry.name == year + ".md", NotebookDay.date(year + "-01-01") != nil else { continue }
                guard entry.kind == "blob" else { throw Self.invalid }
                years.insert(year)
                try await checkPrivacy()
                let snapshot = try await repository.readFile(at: prefix + "todos/" + entry.name, revision: listing.head)
                guard let raw = snapshot.text else { throw Self.invalid }
                try book.todos.pull(year: year, raw: raw)
            }
            for year in original.todos.synced.keys where !years.contains(year) {
                try book.todos.pull(year: year, raw: nil)
            }
            book.head = listing.head
        }
        var files = try await imageAdditions(book, prefix: prefix, head: listing.head)
        if mergedMemory != remoteMemory { files[memoryPath] = Data(mergedMemory.utf8) }
        book.syncedMemory = mergedMemory
        let pages = book.pages.values.filter { !$0.localCopy && ($0.dirty || $0.remoteFilename != nil) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let previousNames = pages.compactMap(\.remoteFilename)
        let managed = Set(previousNames)
        guard managed.isSubset(of: tree.files), managed.count == previousNames.count else { throw Self.invalid }

        var occupied = Set(tree.occupied.subtracting(managed).map { $0.lowercased() })
        var deleting = Set<String>()
        for folder in markers.union(pages.map(\.folder)) {
            guard NotebookFolder.valid(folder), !excludedFolders.contains(where: { NotebookFolder.contains(folder, in: $0) })
            else { throw HakoError(message: "目标文件夹无效或属于另一个笔记本。") }
            var current = folder
            while !current.isEmpty {
                guard !tree.occupied.contains(current) || tree.directories.contains(current) else {
                    throw HakoError(message: "目标文件夹与仓库已有文件冲突。")
                }
                occupied.insert(current.lowercased())
                current = NotebookFolder.parent(current)
            }
            occupied.insert(NotebookFolder.join(folder, NotebookMemoryFile.name).lowercased())
            occupied.insert(NotebookFolder.join(folder, Self.writingGuideName).lowercased())
        }
        for folder in markers.subtracting(tree.markers) {
            let path = NotebookFolder.join(folder, NotebookFolder.marker)
            guard !tree.occupied.contains(path) else { throw Self.invalid }
            files[prefix + path] = Data(NotebookFolder.signature.utf8)
        }
        for folder in tree.markers.subtracting(markers) {
            deleting.insert(prefix + NotebookFolder.join(folder, NotebookFolder.marker))
        }
        // Reserve unchanged paths first. A move retains the original basename where possible.
        var reserved = [UUID: String]()
        for page in pages where !page.needsMove {
            guard let name = page.remoteFilename,
                  page.content == nil || page.filenameTitle == page.content?.title else { continue }
            occupied.insert(name.lowercased())
            reserved[page.id] = name
        }
        for page in pages {
            guard let file = page.file, let format = page.format else { continue }
            let name: String
            if let fixed = reserved[page.id] { name = fixed }
            else if let previous = page.remoteFilename, page.needsMove,
                    page.content == nil || page.filenameTitle == page.content?.title {
                let destination = NotebookFolder.join(page.folder, NotebookFolder.leaf(previous))
                if !occupied.contains(destination.lowercased()) { name = destination }
                else if page.content != nil { name = try NotebookNoteFile.filename(for: page, occupied: occupied) }
                else { throw Self.invalid }
            } else { name = try NotebookNoteFile.filename(for: page, occupied: occupied) }
            book.pages[page.id]?.pendingFolder = nil
            occupied.insert(name.lowercased())
            guard page.dirty || name != page.remoteFilename || imported[page.id] != nil else { continue }
            if let previous = page.remoteFilename, previous != name { deleting.insert(prefix + previous) }
            if page.dirty {
                files[prefix + name] = Data(NotebookNoteFile.encode(file, id: page.id, format: format).utf8)
            } else if let data = imported[page.id] {
                files[prefix + name] = data
            } else if let previous = page.remoteFilename {
                // A rename must preserve the exact Markdown or HTML, including front matter and line endings.
                try await checkPrivacy()
                let snapshot = try await repository.readFile(at: prefix + previous, revision: listing.head)
                guard let raw = snapshot.text, try NotebookNoteFile.decode(raw, format: format)?.id == page.id
                else { throw Self.invalid }
                files[prefix + name] = Data(raw.utf8)
            } else { throw Self.invalid }
            book.pages[page.id]?.remoteFilename = name
            book.pages[page.id]?.filenameTitle = page.content?.title
            book.pages[page.id]?.remoteText = file
        }
        deleting.subtract(files.keys)
        for year in book.todos.dirtyYears {
            let raw = book.todos.markdown(year)
            files[prefix + "todos/" + year + ".md"] = Data(raw.utf8)
            book.todos.synced[year] = raw
        }
        if !files.isEmpty || !deleting.isEmpty {
            try await checkPrivacy()
            switch try await repository.commit(data: files, deleting: deleting, expectedHead: listing.head,
                                                message: GitHubCommitMessage(headline: "更新笔记本")) {
            case .committed(let head): book.head = head
            case .unchanged: break
            case .staleHead: throw HakoError(message: "同步期间仓库有更新，请重新同步。")
            }
        }
        return (book, conflicts)
    }

    private static var invalid: HakoError { HakoError(message: "仓库中的笔记格式有误，已停止同步，未覆盖文件。") }

    private func merge(_ raw: String, id: UUID, format: NotebookContentFormat, filename: String,
                       book: inout NotebookBook, conflicts: inout Int) throws {
        let page = book.pages[id] ?? NotebookPage(id: id)
        guard raw != page.remoteText else { return }
        let incoming = raw == NotebookPage.removed ? nil : try NotebookNoteFile.content(raw, format: format, filename: filename)
        if page.remoteText == incoming?.file && incoming != nil { return }
        if page.content != incoming {
            if page.dirty || page.localCopy, var copy = page.content {
                copy.title += "（本机副本）"
                let copyID = UUID()
                try book.write(copyID, revision: nil, text: copy, source: copy.html == nil ? .manual : .remote)
                book.pages[copyID]?.localCopy = true
                book.pages[copyID]?.pendingFolder = page.folder
                conflicts += 1
            }
            try book.write(id, revision: page.revision, text: incoming, source: .remote)
        }
        book.pages[id]?.remoteText = incoming?.file ?? NotebookPage.removed
        book.pages[id]?.localCopy = false
    }
}
