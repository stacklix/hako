/// Child apps register lazy callbacks; the host owns presentation and navigation.
@MainActor
final class ApplicationNotificationRegistry<Notice, Preview> {
    private struct Handler {
        let isViewing: (Notice) -> Bool
        let preview: (Notice, @escaping () -> Void) -> Preview
    }

    private var handlers: [RemoteNotificationDestination: Handler] = [:]

    func register(for destination: RemoteNotificationDestination,
                  isViewing: @escaping (Notice) -> Bool,
                  preview: @escaping (Notice, @escaping () -> Void) -> Preview) {
        precondition(handlers[destination] == nil, "Notification destination already registered")
        handlers[destination] = Handler(isViewing: isViewing, preview: preview)
    }

    func isViewing(_ notice: Notice, for destination: RemoteNotificationDestination) -> Bool {
        handlers[destination]?.isViewing(notice) ?? false
    }

    func preview(for notice: Notice, destination: RemoteNotificationDestination,
                 onOpen: @escaping () -> Void) -> Preview? {
        handlers[destination]?.preview(notice, onOpen)
    }
}

/// The shell routes an identifier; each child owns loading and presenting it.
@MainActor final class ApplicationRemoteNotificationRegistry {
    private struct Handler {
        let receive: () async -> Void
        let open: (String?) -> Void
    }
    private var handlers: [RemoteNotificationDestination: Handler] = [:]
    func register(for destination: RemoteNotificationDestination,
                  receive: @escaping () async -> Void, open: @escaping (String?) -> Void) {
        precondition(handlers[destination] == nil, "Remote notification destination already registered")
        handlers[destination] = Handler(receive: receive, open: open)
    }
    func receive(_ destination: RemoteNotificationDestination) async { await handlers[destination]?.receive() }
    func open(_ destination: RemoteNotificationDestination, id: String?) { handlers[destination]?.open(id) }
}
