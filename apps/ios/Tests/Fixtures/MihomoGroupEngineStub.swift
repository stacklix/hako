// Linux protocol tests use JSON fixtures in place of YAML. The packaged YAML engine
// is tested separately against the official server patch implementation in Node.
import Foundation
enum MihomoGroupEngine {
    static func document(_ text: String, revision: String? = nil) throws -> MihomoGroupDocument {
        .init(data: try JSONDecoder().decode(MihomoJSON.self, from: Data(text.utf8)))
    }
    static func revision(_ source: String) throws -> String {
        var hash: UInt32 = 2166136261
        for unit in source.utf16 { hash = (hash ^ UInt32(unit)) &* 16777619 }
        return String(format: "%08x", hash)
    }
    static func listenerFile(_ source: String, listeners: [MihomoJSON]) throws -> String {
        var fields = source.isEmpty ? [:] : try document(source).data.object
        fields["listeners"] = .array(listeners)
        return try MihomoListenerFileSnapshot.json(.object(fields))
    }

}
