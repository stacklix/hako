import Foundation

struct NotebookSync {
    let repository: any GitHubRemoteRepository
    let directory: String
    var photos: NotebookPhotos? = nil
    var isCurrent: @MainActor () -> Bool = { true }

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
        guard let photos else { throw NotebookImage.invalid }
        try await checkPrivacy()
        let folder = try await repository.listFiles(in: prefix + "images")
        guard folder.head == head else { throw HakoError(message: "仓库有更新，请重新同步。") }
        let existing = Set(folder.entries.filter { $0.kind == "blob" }.map(\.name))
        let occupied = Set(folder.entries.map(\.name))
        var additions = [String: Data]()
        for image in needed.sorted(by: { $0.name < $1.name }) {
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

    func run(_ original: NotebookBook) async throws -> (NotebookBook, Int) {
        guard let directory = Self.normalizedDirectory(directory) else { throw HakoError(message: "笔记目录无效。") }
        let prefix = directory == "/" ? "" : directory + "/"
        try await checkPrivacy()
        let listing = try await repository.listFiles(in: directory)
        var book = original
        var conflicts = 0
        let unseenYear = original.todos.years.contains { original.todos.synced[$0] == nil }
        let unseenFolder = original.todos.synced.isEmpty && listing.entries.contains { $0.name == "todos" }
        if listing.head != original.head || unseenYear || unseenFolder {
            var found = Set<UUID>()
            for entry in listing.entries {
                guard let format = NotebookContentFormat.allCases.first(where: { entry.name.hasSuffix($0.suffix) }),
                      let id = UUID(uuidString: String(entry.name.dropLast(format.suffix.count))),
                      entry.name == id.uuidString.lowercased() + format.suffix else { continue }
                guard entry.kind == "blob", found.insert(id).inserted,
                      book.pages[id]?.format == nil || book.pages[id]?.format == format else { throw Self.invalid }
                try await checkPrivacy()
                let snapshot = try await repository.readFile(at: prefix + entry.name, revision: listing.head)
                guard let raw = snapshot.text else { throw Self.invalid }
                try merge(raw, id: id, format: format, book: &book, conflicts: &conflicts)
            }
            for page in original.pages.values where page.remoteText != nil && !found.contains(page.id) {
                // A file removed outside Hako must not be silently recreated or erase the local copy.
                if page.content != nil {
                    conflicts += 1
                    book.pages[page.id]?.localCopy = true
                }
                book.pages[page.id]?.remoteText = nil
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
        for page in book.pages.values where page.dirty {
            guard let file = page.file else { continue }
            files[prefix + page.filename] = Data(file.utf8)
            book.pages[page.id]?.remoteText = file
        }
        for year in book.todos.dirtyYears {
            let raw = book.todos.markdown(year)
            files[prefix + "todos/" + year + ".md"] = Data(raw.utf8)
            book.todos.synced[year] = raw
        }
        if !files.isEmpty {
            try await checkPrivacy()
            switch try await repository.commit(data: files, expectedHead: listing.head,
                                                message: GitHubCommitMessage(headline: "更新笔记本")) {
            case .committed(let head): book.head = head
            case .unchanged: break
            case .staleHead: throw HakoError(message: "同步期间仓库有更新，请重新同步。")
            }
        }
        return (book, conflicts)
    }

    private static var invalid: HakoError { HakoError(message: "仓库中的笔记格式有误，已停止同步，未覆盖文件。") }

    private func merge(_ raw: String, id: UUID, format: NotebookContentFormat, book: inout NotebookBook, conflicts: inout Int) throws {
        let page = book.pages[id] ?? NotebookPage(id: id)
        guard raw != page.remoteText else { return }
        var incoming: NotebookText?
        if raw != NotebookPage.removed && format == .html {
            incoming = try NotebookText.readHTML(raw)
        } else if raw != NotebookPage.removed {
            guard raw.hasPrefix("# "), let split = raw.range(of: "\n\n") else { throw Self.invalid }
            let title = String(raw[..<split.lowerBound].dropFirst(2))
            var body = String(raw[split.upperBound...])
            if body.hasSuffix("\n") { body.removeLast() }
            let value = NotebookText(title: title, body: body)
            guard value.valid else { throw Self.invalid }
            incoming = value
        }
        if page.remoteText == incoming?.file && incoming != nil { return }
        if page.content != incoming {
            if page.dirty || page.localCopy, var copy = page.content {
                copy.title += "（本机副本）"
                let copyID = UUID()
                try book.write(copyID, revision: nil, text: copy, source: copy.html == nil ? .manual : .remote)
                book.pages[copyID]?.localCopy = true
                conflicts += 1
            }
            try book.write(id, revision: page.revision, text: incoming, source: .remote)
        }
        book.pages[id]?.remoteText = incoming?.file ?? NotebookPage.removed
        book.pages[id]?.localCopy = false
    }
}
