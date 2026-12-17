import Foundation

struct RandomStringGenerator {
    static let lengthRange = 1...1024
    static let digits = Array("0123456789")
    static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
    static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let punctuation = Array("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

    enum PunctuationPreset: String, CaseIterable, Identifiable, Sendable {
        case s, a, b, c, d, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .s: "S 级（3 个）"
            case .a: "A 级及以上（7 个）"
            case .b: "B 级及以上（13 个）"
            case .c: "C 级及以上（27 个）"
            case .d: "D 级及以上（全部 32 个）"
            case .custom: "自定义集合"
            }
        }
        var characters: [Character] {
            switch self {
            case .s: Array("-_.")
            case .a: Self.s.characters + Array("~@+,")
            case .b: Self.a.characters + Array("!^%=:/")
            case .c: Self.b.characters + Array("#&*?;(){}<>|[]")
            case .d: Self.c.characters + Array("\"'\\$`")
            case .custom: []
            }
        }
    }

    var length = 16
    var includesDigits = true
    var includesLowercase = true
    var includesUppercase = true
    var includesPunctuation = false
    var punctuationPreset: PunctuationPreset = .s
    var customPunctuation = ""

    var punctuationCharacters: [Character] {
        guard punctuationPreset == .custom else { return punctuationPreset.characters }
        var seen = Set<Character>()
        return Array(customPunctuation.filter { seen.insert($0).inserted })
    }

    private var groups: [[Character]] {
        var groups: [[Character]] = []
        if includesDigits { groups.append(Self.digits) }
        if includesLowercase { groups.append(Self.lowercase) }
        if includesUppercase { groups.append(Self.uppercase) }
        if includesPunctuation { groups.append(punctuationCharacters) }
        return groups
    }

    var validationMessage: String? {
        guard Self.lengthRange.contains(length) else { return "长度请输入 1–1024 之间的整数。" }
        if includesPunctuation, punctuationPreset == .custom {
            guard !customPunctuation.isEmpty else { return "请输入自定义标点符号集合。" }
            let allowed = Set(Self.punctuation)
            guard customPunctuation.allSatisfy({ allowed.contains($0) }) else {
                return "自定义集合仅支持英文半角标点符号，不能包含字母、数字、空白或全角字符。"
            }
        }
        guard !groups.isEmpty else { return "请至少选择一种字符类型。" }
        guard length >= groups.count else { return "当前选择了 \(groups.count) 种字符类型，长度至少需要 \(groups.count) 位。" }
        return nil
    }

    enum GenerationError: LocalizedError {
        case invalidOptions(String)

        var errorDescription: String? {
            switch self {
            case .invalidOptions(let message): message
            }
        }
    }

    func generate() throws -> String {
        if let validationMessage { throw GenerationError.invalidOptions(validationMessage) }
        var random = SystemRandomNumberGenerator()
        let selectedGroups = groups
        let characters = selectedGroups.flatMap { $0 }
        // Seed every selected type, fill from the combined pool, then randomize positions.
        var result = selectedGroups.map { $0.randomElement(using: &random)! }
        for _ in result.count..<length {
            result.append(characters.randomElement(using: &random)!)
        }
        result.shuffle(using: &random)
        return String(result)
    }
}
