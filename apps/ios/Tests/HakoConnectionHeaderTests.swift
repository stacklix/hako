import Foundation

@main struct HakoConnectionHeaderTests {
    static func main() throws {
        let original = [
            HakoConnectionHeader(id: "app", name: "x-App-ID", value: "sample-app"),
            HakoConnectionHeader(id: "token", name: "X-App-Token", value: "sample-token"),
            HakoConnectionHeader(id: "custom", name: "X-Service", value: "router")
        ]
        precondition(HakoConnectionHeader.authenticationValue("X-App-Id", in: original) == "sample-app")
        precondition(HakoConnectionHeader.settingAuthentication("X-App-Id", value: "sample-app", in: original) == original,
                     "Displaying existing authentication must not rewrite headers or their IDs")
        let changed = HakoConnectionHeader.settingAuthentication("X-App-Token", value: "replacement", in: original)
        precondition(changed.first { $0.id == "token" }?.value == "replacement")
        precondition(changed.filter { $0.id != "token" } == original.filter { $0.id != "token" })
        let cleared = HakoConnectionHeader.settingAuthentication("X-App-Token", value: "", in: changed)
        precondition(cleared.map(\.id) == ["app", "custom"], "Clearing a fixed field removes only that header")
        let appended = HakoConnectionHeader.settingAuthentication("X-App-Token", value: "added", in: cleared)
        precondition(appended.count == 3 && appended.last?.name == "X-App-Token")
        precondition(HakoConnectionHeader.settingAuthentication("X-Service", value: "no", in: original) == original)

        let local = [HakoConnectionHeader(id: "local", name: "X-Service", value: "local")]
        _ = HakoConnectionHeader.settingAuthentication("X-App-Id", value: "public", in: original)
        precondition(local.count == 1 && local[0].value == "local", "Public edits must not mutate local headers")
        let edited = try HakoConnectionHeader(id: "custom", name: " X-Service ", value: "updated")
            .validated(among: original, reservedNames: HakoConnectionHeader.authenticationNames)
        precondition(edited.id == "custom" && edited.name == "X-Service")
        for header in [
            HakoConnectionHeader(name: "x-service", value: "duplicate"),
            HakoConnectionHeader(name: "X-App-ID", value: "reserved"),
            HakoConnectionHeader(name: "invalid:name", value: "value"),
            HakoConnectionHeader(name: "X-New", value: "injected\r\nX-Other: value"),
            HakoConnectionHeader(name: "X-New", value: "control\u{7f}")
        ] {
            do {
                _ = try header.validated(among: original, reservedNames: HakoConnectionHeader.authenticationNames)
                fatalError("Invalid header accepted")
            } catch { }
        }
        precondition(original[2].value == "router", "Cancelled or failed edits keep the original array unchanged")
        print("Connection header authentication projection, identity preservation, isolated edits and validation passed")
    }
}
