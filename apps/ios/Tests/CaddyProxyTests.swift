import Foundation

@main struct CaddyProxyTests {
    static func main() throws {
        func rejects(file: StaticString = #fileID, line: UInt = #line, _ operation: () throws -> Void) {
            do { try operation(); fatalError("Expected invalid Caddy configuration to be rejected", file: file, line: line) }
            catch is CaddyProxyError { }
            catch is ArcaneFailure { }
            catch { fatalError("Unexpected error type") }
        }
        var api = CaddyProxyRule(id: "api", name: "API", match: .init(pathMode: .prefix, path: "/foo", headers: [.init(name: "x-app-token", value: "fixture.a+b*value")]), stripPrefix: true)
        var console = CaddyProxyRule(id: "console", name: "Console", match: .init(pathMode: .any, path: "", headers: [.init(name: "X-App-Token", value: "other"), .init(name: "X-Service", value: "console")]))
        console.enabled = false
        var config = CaddyProxyConfiguration(sites: [.init(id: "public", name: "Public", listen: ":18081", rules: [api, console]), .init(id: "lan", name: "LAN", listen: ":18082", rules: [.init(id: "api", name: "LAN API")])])
        _ = try config.validated()
        let headers = ["X-App-Token": "fixture.a+b*value"]
        precondition(api.matches(path: "/foo", headers: headers))
        precondition(api.matches(path: "/foo/a", headers: headers))
        precondition(!api.matches(path: "/foobar", headers: headers))
        precondition(!api.matches(path: "/foo/a", headers: [:]))
        precondition(!api.matches(path: "/foo", headers: ["X-App-Token": "wrong"]))
        api.match.headers.append(.init(name: "X-Client", value: "hako"))
        precondition(!api.matches(path: "/foo", headers: headers), "Header conditions are AND")
        api.match.headers.removeLast()
        var precise = api; precise.match.pathMode = .exact; precise.stripPrefix = false
        precondition(!precise.matches(path: "/foo/a", headers: headers))
        let winner = config.sites[0].rules.first { $0.matches(path: "/foo", headers: headers) }
        precondition(winner?.id == "api")
        precondition(config.protectedRequestHeaders.filter { $0 == "X-App-Token" }.count == 1)
        precondition(!config.protectedRequestHeaders.contains("X-Service"), "Service is explicitly allowed in access logs")

        var service = CaddyProxyRule.new(.service)
        service.id = "service"; service.name = "Qinglong"; service.service = "qinglong"; service.token = "fixture-token"
        var publicPath = CaddyProxyRule(id: "public-path", name: "Public", match: .init(pathMode: .prefix, path: "/foo"))
        let site = CaddyProxySite(id: "priority", name: "Priority", listen: ":18083", rules: [publicPath, service, api])
        let serviceHeaders = ["x-service": "qinglong", "x-app-token": "fixture-token"]
        precondition(site.selectedRule(path: "/foo", headers: serviceHeaders)?.id == "service", "Service wins even when path was earlier")
        precondition(service.authorizes(headers: serviceHeaders))
        precondition(!service.authorizes(headers: ["X-Service": "qinglong", "X-App-Token": "wrong"]))
        precondition(site.selectedRule(path: "/foo", headers: ["X-Service": "unknown"]) == nil, "Unknown Service must never reach public paths")
        precondition(site.selectedRule(path: "/foo", headers: [:])?.id == publicPath.id)
        precondition(site.selectedRule(path: "/foobar", headers: [:]) == nil)
        precondition(!api.authorizes(headers: [:]))
        precondition(api.forwardedPath("/foo") == "/" && api.forwardedPath("/foo/a") == "/a")
        publicPath.match.pathMode = .exact; publicPath.stripPrefix = true
        try publicPath.validate()
        precondition(publicPath.forwardedPath("/foo") == "/")
        var broken = service; broken.token = ""; rejects { try broken.validate() }
        var duplicate = config; duplicate.sites[0].rules += [api]; rejects { _ = try duplicate.validated() }
        broken = service; broken.match.pathMode = .prefix; broken.match.path = "/foo"; rejects { try broken.validate() }
        broken = service; broken.enabled = false
        precondition(CaddyProxySite(rules: [publicPath, broken]).selectedRule(path: "/foo", headers: serviceHeaders) == nil)

        let literal = CaddyProxyRule(id: "literal", name: "Literal", match: .init(pathMode: .prefix, path: "/a.b+", headers: [.init(name: "X-App-Token", value: #"literal\slash"quote"#)]))
        config.sites[0].rules.append(literal)
        let original = "# handwritten prefix\r\n# hako:caddy version=1\r\n# hako:managed-begin\r\n# hako:managed-end\r\n# handwritten suffix\r\n"
        let empty = try CaddyProxyDocument(source: original)
        let generated = try empty.generated(config)
        precondition(generated.contains(#""~^/foo(/|$)""#), "Ordinary paths must not gain a literal backslash")
        precondition(generated.contains(#"`~^/a\.b\+(/|$)`"#), "Regex metacharacters retain one escape")
        precondition(generated.contains(#"`literal\slash"quote`"#), "Token characters must remain literal")
        precondition(generated.hasPrefix(empty.prefix) && generated.hasSuffix(empty.suffix), "Keep unmanaged bytes including CRLF")
        let document = try CaddyProxyDocument(source: generated)
        precondition(document.configuration == config)
        let regenerated = try document.generated(config)
        precondition(regenerated == generated, "Generation must be idempotent")
        precondition(generated.components(separatedBy: "(access_log)").count == 2)
        precondition(generated.components(separatedBy: "reverse_proxy ").count == 3, "One shared HTTP proxy per listener, not per service")
        precondition(!generated.contains("handle @r"))
        precondition(generated.components(separatedBy: "    map ").count == 5, "Only two routing maps per listener")
        precondition(!generated.contains("hako_spublic_backend"), "Request-local parameter names stay readable")
        precondition(generated.contains("map {path}") && generated.contains("(/|$)"))
        precondition(generated.contains("uri @strip_path strip_prefix") && generated.contains("{vars.prefix}"))
        precondition(generated.contains("map {header.X-Service}") && generated.contains("fixture.a+b*value"))
        precondition(!generated.contains("import access_log hako_spublic_rconsole"), "Disabled rules are absent from routing")
        precondition(generated.contains("request>headers>Authorization delete"))
        precondition(generated.contains("request>headers>Proxy-Authorization delete"))
        precondition(generated.contains("request>headers>Cookie delete"))
        precondition(generated.contains("resp_headers>Set-Cookie delete"), "Caddy's response fields are resp_headers")
        precondition(!generated.contains("request>headers>X-Service delete"))
        for key in ["hako_spublic_access", "hako_slan_access"] {
            precondition(generated.contains("import access_log " + key) && generated.contains("log_name " + key))
        }
        precondition(generated.components(separatedBy: "import access_log ").count == 3, "One access logger per listener, including failed requests")
        precondition(!generated.contains("log_name @") && !generated.contains("{rule}"))
        precondition(generated.contains("log_append <service {service}"))
        let preview = try document.preview(config)
        precondition(preview.contains("map {header.X-Service}") && !preview.contains(CaddyProxyDocument.metadata))
        precondition(preview.contains(CaddyProxyDocument.quote("fixture.a+b*value")), "Preview uses the real escaped Header value")
        precondition(!preview.contains("handwritten prefix") && !preview.contains("handwritten suffix"))
        let fullPreview = try document.preview(config, scope: .full)
        precondition(fullPreview.hasPrefix(empty.prefix) && fullPreview.hasSuffix(empty.suffix))
        let shownMetadata = try document.preview(config, includeMetadata: true)
        precondition(shownMetadata.contains(CaddyProxyDocument.metadata))
        let encoded = try JSONEncoder().encode(config).base64EncodedString()
        precondition(!preview.contains(encoded), "Opaque metadata is collapsed by default")
        let sorted = config.sites[0].rules.reversed()
        config.sites[0].rules = Array(sorted)
        config.sites[0].rules[config.sites[0].rules.firstIndex { $0.id == "console" }!].enabled = true
        let ordered = try document.generated(config)
        precondition(ordered.range(of: #"`~^/a\.b\+(/|$)`"#)!.lowerBound < ordered.range(of: #""~^/foo(/|$)""#)!.lowerBound, "Path priority stays in table order")
        let diff = CaddyProxyDiff.text(old: "keep\nold\ntail", new: "keep\nnew\ntail")
        precondition(diff.contains("− old") && diff.contains("+ new") && diff.contains("  tail"))
        rejects { _ = try CaddyProxyDocument(source: original + "# hako:caddy version=1\n") }
        rejects { _ = try CaddyProxyDocument(source: original.replacingOccurrences(of: "version=1", with: "version=2")) }
        rejects { _ = try CaddyProxyDocument(source: original.replacingOccurrences(of: "# hako:managed-end", with: "")) }
        rejects { _ = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "reverse_proxy {vars.", with: "reverse_proxy unexpected-{vars.")) }
        rejects { _ = try CaddyProxyDocument(source: "{\n log { level INFO }\n}\n" + original) }
        rejects { _ = try CaddyProxyDocument(source: "(access_log) {}\n" + original) }
        rejects { _ = try CaddyProxyDocument(source: original.replacingOccurrences(of: "# hako:managed-end", with: "respond 200\n# hako:managed-end")) }
        for address in ["proxy.example.com", "http://proxy.example.com:8080", "https://api.example.com", ":8080"] { try CaddyProxyValidation.listen(address) }
        for address in ["example.com { respond 200 }", "example.com/path", ":0", ":65536", "example.com\n:8080"] { rejects { try CaddyProxyValidation.listen(address) } }
        var invalid = api; invalid.match.path = "/foo*"; rejects { try invalid.validate() }
        invalid = api; invalid.match.headers[0].value = "{$ENV}"; rejects { try invalid.validate() }
        invalid = api; invalid.match.headers.append(.init(name: "X-App-Token", value: "duplicate")); rejects { try invalid.validate() }

        let details = try JSONDecoder().decode(ArcaneContainerDetails.self, from: Data(#"{"id":"caddy","mounts":[{"type":"bind","source":"/opt/docker/caddy/Caddyfile","destination":"/etc/caddy/Caddyfile","rw":true},{"type":"volume","destination":"/data","rw":true}]}"#.utf8))
        try CaddyProxyApply.checkMounts(details, workingDirectory: "/opt/docker/caddy")
        rejects { try CaddyProxyApply.checkMounts(details, workingDirectory: "/another/project") }

        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("hako-caddy-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let fake = fixture.appendingPathComponent("caddy")
        try Data("#!/bin/sh\ncase \"$1\" in\n validate) [ \"$CADDY_TEST_FAIL\" != validate ] ;;\n reload) [ \"$CADDY_TEST_FAIL\" != reload ] ;;\n *) exit 2 ;;\nesac\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        for (name, failure, external, expected) in [("success", "", false, 0), ("conflict", "", true, 41), ("validate", "validate", false, 43), ("reload", "reload", false, 47)] {
            let dir = fixture.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("Caddyfile")
            try Data((external ? "external content" : original).utf8).write(to: file)
            let script = try CaddyProxyApply.script(baseline: original, proposed: generated, token: "test-" + name,
                config: file.path, backups: dir.appendingPathComponent("backups").path, lock: dir.appendingPathComponent("lock").path)
            _ = try ArcaneCommandExecutor.script(script, token: "test", maxBytes: 900_000)
            let task = Process(); task.executableURL = URL(fileURLWithPath: "/bin/sh"); task.arguments = ["-c", script]
            var env = ProcessInfo.processInfo.environment; env["PATH"] = fixture.path + ":" + (env["PATH"] ?? "/usr/bin:/bin"); env["CADDY_TEST_FAIL"] = failure
            task.environment = env; try task.run(); task.waitUntilExit()
            precondition(task.terminationStatus == expected, "Unexpected apply phase for " + name)
            let actual = try String(contentsOf: file, encoding: .utf8)
            precondition(actual == (external ? "external content" : [0, 47].contains(expected) ? generated : original))
            let backup = dir.appendingPathComponent("backups/test-" + name + ".Caddyfile")
            precondition(FileManager.default.fileExists(atPath: backup.path) == [0, 47].contains(expected))
            if [0, 47].contains(expected) { let saved = try String(contentsOf: backup, encoding: .utf8); precondition(saved == original) }
            precondition(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("lock").path))
        }
        precondition(CaddyProxyApply.failure(47, token: "test").outcomeUnknown == true)
        precondition(CaddyProxyApply.failure(43, token: "test").outcomeUnknown != true)
        if CommandLine.arguments.count > 1 { try Data(ordered.utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
        print("PASS: Service-first map selection, auth, public paths, ordering, boundaries, Token privacy, markers, external content, conflict and apply phases")
    }
}
