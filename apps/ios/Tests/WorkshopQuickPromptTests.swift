import Foundation

@main struct WorkshopQuickPromptTests {
    static func main() throws {
        let prompt = WorkshopQuickPrompt(name: "Review", text: "Review this project without changing files.")
        precondition(prompt.valid)
        let restored = try JSONDecoder().decode(WorkshopQuickPrompt.self, from: JSONEncoder().encode(prompt))
        precondition(restored == prompt)
        precondition(!WorkshopQuickPrompt(name: "", text: "Review").valid)
        precondition(!WorkshopQuickPrompt(name: "Review", text: String(repeating: "x", count: 4001)).valid)
        print("PASS: quick prompt validation and persistence")
    }
}
