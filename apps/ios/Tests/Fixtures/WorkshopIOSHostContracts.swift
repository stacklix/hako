// The console/workshop typecheck isolates notification registration from the App host.
#if os(iOS)
@MainActor final class BuildPushSubscription {
    static let shared = BuildPushSubscription()
    func syncHako() async { }
}
#endif
