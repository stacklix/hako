// Only used by the isolated Qinglong store typecheck, which does not instantiate the host.
enum AppServices {
    @MainActor static func frpHTTP() -> any FRPHTTPAccess { fatalError("Host service is not used in a typecheck") }
}
