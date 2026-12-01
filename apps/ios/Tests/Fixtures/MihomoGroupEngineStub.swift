// Linux protocol tests use JSON fixtures in place of YAML. The packaged YAML engine
// is tested separately against the official server patch implementation in Node.
import Foundation
enum MihomoGroupEngine {
    static func document(_ text: String, revision: String? = nil) throws -> MihomoGroupDocument {
        .init(data: try JSONDecoder().decode(MihomoJSON.self, from: Data(text.utf8)))
    }
}
