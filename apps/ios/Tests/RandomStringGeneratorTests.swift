import Foundation

@main struct RandomStringGeneratorTests {
    static func main() throws {
        let groups = [RandomStringGenerator.digits, RandomStringGenerator.lowercase,
                      RandomStringGenerator.uppercase, RandomStringGenerator.punctuation]
        precondition(groups.map { $0.count } == [10, 26, 26, 32])
        precondition(Set(groups.flatMap { $0 }).count == 94)

        for mask in 1..<16 {
            let selected = groups.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
            let allowed = Set(selected.flatMap { $0 })
            for length in [selected.count, 16, 1024] {
                let options = RandomStringGenerator(length: length,
                    includesDigits: mask & 1 != 0, includesLowercase: mask & 2 != 0,
                    includesUppercase: mask & 4 != 0, includesPunctuation: mask & 8 != 0,
                    punctuationPreset: .d)
                for _ in 0..<20 {
                    let result = try options.generate()
                    precondition(result.count == length)
                    precondition(result.allSatisfy { allowed.contains($0) })
                    for group in selected {
                        precondition(result.contains { group.contains($0) }, "Every selected type must be present")
                    }
                }
            }
        }

        func rejects(_ options: RandomStringGenerator) {
            precondition(options.validationMessage != nil)
            do {
                _ = try options.generate()
                preconditionFailure("Invalid configuration must fail")
            } catch {
                precondition(error.localizedDescription == options.validationMessage)
            }
        }
        for length in [Int.min, -1, 0, 1025, Int.max] {
            rejects(RandomStringGenerator(length: length))
        }
        rejects(RandomStringGenerator(includesDigits: false, includesLowercase: false, includesUppercase: false))
        rejects(RandomStringGenerator(length: 1))
        rejects(RandomStringGenerator(length: 3, includesPunctuation: true))
        let defaultResult = try RandomStringGenerator().generate()
        precondition(defaultResult.count == 16)

        let presets = RandomStringGenerator.PunctuationPreset.allCases.filter { $0 != .custom }
        precondition(RandomStringGenerator().punctuationPreset == .s)
        precondition(presets.map { $0.characters.count } == [3, 7, 13, 27, 32])
        let additions = ["-_.", "~@+,", "!^%=:/", "#&*?;(){}<>|[]", "\"'\\$`"]
        for (index, preset) in presets.enumerated() {
            let higher = index == 0 ? Set<Character>() : Set(presets[index - 1].characters)
            let current = Set(preset.characters)
            precondition(higher.isSubset(of: current))
            precondition(current.subtracting(higher) == Set(additions[index]),
                         "Each threshold must add only symbols assigned to that compatibility grade")
        }
        precondition(Set(presets.last!.characters) == Set(RandomStringGenerator.punctuation),
                     "Five grades must cover all 32 ASCII punctuation characters exactly once")
        for preset in presets {
            let allowed = Set(preset.characters)
            precondition(allowed.count == preset.characters.count)
            let options = RandomStringGenerator(length: 128, includesDigits: false,
                includesLowercase: false, includesUppercase: false, includesPunctuation: true,
                punctuationPreset: preset)
            for _ in 0..<20 {
                let result = try options.generate()
                precondition(result.count == 128 && result.allSatisfy { allowed.contains($0) },
                             "Each punctuation preset must enforce its exact alphabet")
            }
        }
        var custom = RandomStringGenerator(length: 64, includesDigits: false,
            includesLowercase: false, includesUppercase: false, includesPunctuation: true,
            punctuationPreset: .custom, customPunctuation: "!!--!_")
        precondition(custom.punctuationCharacters == Array("!-_"), "Duplicate symbols must not be weighted more heavily")
        for _ in 0..<20 {
            let result = try custom.generate()
            precondition(result.count == 64 && result.allSatisfy { "!-_".contains($0) })
        }
        custom.customPunctuation = "!"
        let singleSymbolResult = try custom.generate()
        precondition(singleSymbolResult == String(repeating: "!", count: 64))
        for invalid in ["", " ", "!\n", "!\r", "!\t", "!a", "!1", "！", "“”", "😀", "!\u{200B}", "!\u{301}"] {
            custom.customPunctuation = invalid
            rejects(custom)
        }
        custom.includesPunctuation = false; custom.includesDigits = true
        let withoutSymbols = try custom.generate()
        precondition(withoutSymbols.allSatisfy { RandomStringGenerator.digits.contains($0) },
                     "An inactive custom alphabet must not affect other selected types")
        custom.includesPunctuation = true; custom.includesLowercase = true; custom.includesUppercase = true
        custom.customPunctuation = "-_"; custom.length = 4
        for _ in 0..<100 {
            let result = try custom.generate()
            for group in [RandomStringGenerator.digits, RandomStringGenerator.lowercase, RandomStringGenerator.uppercase, Array("-_")] {
                precondition(result.contains { group.contains($0) })
            }
        }
        try savedPunctuationSets()
        print("Random string generator and saved punctuation collection tests passed")
    }

    static func savedPunctuationSets() throws {
        let suite = "hako-random-string-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let empty = try RandomStringPunctuationLibrary.load(defaults: defaults)
        precondition(empty.isEmpty)
        let first = RandomStringPunctuationSet(name: "  Server Key  ", symbols: "!!--!_")
        let second = RandomStringPunctuationSet(name: "URL", symbols: "-_.~")
        let saved = try RandomStringPunctuationLibrary.save([first, second], defaults: defaults)
        precondition(saved[0].id == first.id && saved[0].name == "Server Key" && saved[0].symbols == "!-_")
        precondition(saved[1] == second)
        let reopened = UserDefaults(suiteName: suite)!
        let restored = try RandomStringPunctuationLibrary.load(defaults: reopened)
        precondition(restored == saved, "A reopened library restores all named sets")
        var edited = saved; edited[0].symbols = "!@#"
        try RandomStringPunctuationLibrary.save(edited, defaults: defaults)
        let restoredEdit = try RandomStringPunctuationLibrary.load(defaults: defaults)
        precondition(restoredEdit == edited, "Editing retains the collection identity")
        let baseline = defaults.data(forKey: RandomStringPunctuationLibrary.storageKey)
        for invalid in [RandomStringPunctuationSet(name: "", symbols: "!"),
                        RandomStringPunctuationSet(name: "Bad", symbols: "!a"),
                        RandomStringPunctuationSet(name: "Bad", symbols: " "),
                        RandomStringPunctuationSet(name: "Bad", symbols: "！"),
                        RandomStringPunctuationSet(name: "Bad", symbols: "")] {
            do { try RandomStringPunctuationLibrary.save(edited + [invalid], defaults: defaults); preconditionFailure("Invalid set saved") }
            catch is RandomStringGenerator.GenerationError { }
            precondition(defaults.data(forKey: RandomStringPunctuationLibrary.storageKey) == baseline)
        }
        for duplicate in [RandomStringPunctuationSet(name: "SERVER KEY", symbols: "?"), edited[0]] {
            do { try RandomStringPunctuationLibrary.save(edited + [duplicate], defaults: defaults); preconditionFailure("Duplicate set saved") }
            catch is RandomStringGenerator.GenerationError { }
            precondition(defaults.data(forKey: RandomStringPunctuationLibrary.storageKey) == baseline)
        }
        try RandomStringPunctuationLibrary.save(edited.filter { $0.id != first.id }, defaults: defaults)
        let afterDeletion = try RandomStringPunctuationLibrary.load(defaults: defaults)
        precondition(afterDeletion == [second], "Deleting one set preserves the other")
        defaults.set(Data("invalid JSON".utf8), forKey: RandomStringPunctuationLibrary.storageKey)
        do { _ = try RandomStringPunctuationLibrary.load(defaults: defaults); preconditionFailure("Corrupt data must not become an empty library") }
        catch is DecodingError { }
        precondition(defaults.data(forKey: RandomStringPunctuationLibrary.storageKey) == Data("invalid JSON".utf8))
    }
}
