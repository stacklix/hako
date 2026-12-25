import Foundation

@main struct QRCodePayloadTests {
    static func main() throws {
        for text in ["Hako 123", "中文二维码\n第二行 🧭", "  前后空格\n", "\t", "\u{0}", String(repeating: "a", count: 2_000)] {
            let payload = try QRCodePayload(text)
            precondition(payload.data == Data(text.utf8), "Preserve every input byte")
        }
        let chinese = try QRCodePayload(String(repeating: "中", count: 666))
        precondition(chinese.data.count == 1_998)
        for text in ["", String(repeating: "a", count: 2_001), String(repeating: "中", count: 667), String(repeating: "🧭", count: 501)] {
            do { _ = try QRCodePayload(text); preconditionFailure("Invalid size accepted") }
            catch let error as QRCodeGenerationError {
                precondition(error.localizedDescription == (text.isEmpty ? QRCodeGenerationError.empty : .tooLong).localizedDescription)
            }
        }
        print("QRCode payload: UTF-8, whitespace, newlines and byte boundaries passed")
    }
}
