@main
struct ApplicationNotificationRegistryTests {
    struct Preview {
        let notice: String
        let onOpen: () -> Void
    }

    @MainActor
    final class Runtime {
        var visibleNotice: String?
    }

    @MainActor
    static func main() async {
        let registry = ApplicationNotificationRegistry<String, Preview>()
        var created = 0
        var runtime: Runtime?
        var previews = 0
        var opened = 0

        func resolve() -> Runtime {
            if let runtime { return runtime }
            created += 1
            let value = Runtime()
            runtime = value
            return value
        }

        precondition(!registry.isViewing("notice", for: .codeWorkshop))
        precondition(registry.preview(for: "notice", destination: .codeWorkshop, onOpen: {}) == nil)
        registry.register(for: .codeWorkshop,
            isViewing: { resolve().visibleNotice == $0 },
            preview: { notice, onOpen in
                previews += 1
                return Preview(notice: notice, onOpen: onOpen)
            })
        precondition(created == 0 && previews == 0, "Registration must not create runtime or preview objects")
        precondition(!registry.isViewing("notice", for: .builds))
        precondition(registry.preview(for: "notice", destination: .builds, onOpen: {}) == nil)
        precondition(created == 0 && previews == 0, "An unrelated destination must not invoke child callbacks")

        precondition(!registry.isViewing("notice", for: .codeWorkshop))
        precondition(created == 1)
        runtime?.visibleNotice = "notice"
        precondition(registry.isViewing("notice", for: .codeWorkshop))
        precondition(!registry.isViewing("other-notice", for: .codeWorkshop))
        runtime?.visibleNotice = nil
        precondition(!registry.isViewing("notice", for: .codeWorkshop), "Visibility must be read for every notification")
        precondition(created == 1 && previews == 0, "Visibility checks must not construct a preview")

        let preview = registry.preview(for: "notice", destination: .codeWorkshop, onOpen: { opened += 1 })!
        precondition(preview.notice == "notice" && previews == 1)
        precondition(opened == 0, "Constructing a preview must not navigate")
        preview.onOpen()
        precondition(opened == 1, "The child preview must retain the host navigation callback")
        let remote = ApplicationRemoteNotificationRegistry()
        var receipts = 0
        var openedID: String?
        remote.register(for: .investmentReference, receive: { receipts += 1 }, open: { openedID = $0 })
        precondition(receipts == 0 && openedID == nil, "Registration must remain lazy")
        await remote.receive(.codeWorkshop)
        precondition(receipts == 0)
        await remote.receive(.investmentReference)
        remote.open(.investmentReference, id: "finance-event")
        precondition(receipts == 1 && openedID == "finance-event", "Route the notice identifier to its owning child")
        print("PASS: lazy notification registration, live visibility, destination isolation and deferred preview navigation")
    }
}
