import Foundation

struct RandomStringPunctuationSet: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var symbols = ""

    func normalized() throws -> Self {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty, value.name.count <= 80, !value.name.contains(where: \.isNewline) else {
            throw RandomStringGenerator.GenerationError.invalidOptions("集合名称请输入 1–80 个字符，不包含换行。")
        }
        value.symbols = try Self.normalizedSymbols(symbols)
        return value
    }

    static func normalizedSymbols(_ symbols: String) throws -> String {
        let options = RandomStringGenerator(length: 1, includesDigits: false, includesLowercase: false,
            includesUppercase: false, includesPunctuation: true, punctuationPreset: .custom, customPunctuation: symbols)
        if let message = options.validationMessage { throw RandomStringGenerator.GenerationError.invalidOptions(message) }
        return String(options.punctuationCharacters)
    }
}

enum RandomStringPunctuationLibrary {
    static let storageKey = "hako.random-string.punctuation-sets"

    static func load(defaults: UserDefaults = .standard) throws -> [RandomStringPunctuationSet] {
        guard let stored = defaults.object(forKey: storageKey) else { return [] }
        guard let data = stored as? Data else {
            throw RandomStringGenerator.GenerationError.invalidOptions("本机集合数据格式无效，原有内容未改动。")
        }
        return try validated(JSONDecoder().decode([RandomStringPunctuationSet].self, from: data))
    }

    @discardableResult
    static func save(_ sets: [RandomStringPunctuationSet], defaults: UserDefaults = .standard) throws -> [RandomStringPunctuationSet] {
        let values = try validated(sets)
        defaults.set(try JSONEncoder().encode(values), forKey: storageKey)
        return values
    }

    private static func validated(_ sets: [RandomStringPunctuationSet]) throws -> [RandomStringPunctuationSet] {
        let values = try sets.map { try $0.normalized() }
        guard Set(values.map(\.id)).count == values.count,
              Set(values.map { $0.name.lowercased() }).count == values.count else {
            throw RandomStringGenerator.GenerationError.invalidOptions("集合名称不能重复，请使用不同名称。")
        }
        return values
    }
}
