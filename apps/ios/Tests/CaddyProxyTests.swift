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
        var console = CaddyProxyRule(id: "console", name: "Console", match: .init(pathMode: .any, path: "", headers: [.init(name: "X-App-Token", value: "other"), .init(name: "X-App-Id", value: "console")]))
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
        precondition(!config.protectedRequestHeaders.contains("X-App-Id"), "Service is explicitly allowed in access logs")

        var newPath = CaddyProxyRule.new(.path)
        precondition(!newPath.requiresToken && newPath.token.isEmpty)
        newPath.id = "new-path"; newPath.name = "Public path"
        newPath.match.path = "/public"; newPath.upstream = .init(host: "backend", port: 8080)
        try newPath.validate()
        precondition(newPath.authorizes(headers: [:]))
        precondition(newPath.authorizes(headers: ["X-App-Token": "irrelevant"]))
        let pathSite = CaddyProxySite(id: "path-only", name: "Paths", listen: ":18084", rules: [newPath])
        precondition(pathSite.selectedRule(path: "/public/a", headers: [:])?.id == newPath.id)
        precondition(pathSite.selectedRule(path: "/public/a", headers: ["X-App-Token": "wrong"])?.authorizes(headers: [:]) == true)
        let publicFile = try CaddyProxyDocument.managed(.init(sites: [pathSite]))
        let publicReadback = try CaddyMapParser.configuration(publicFile)
        precondition(publicReadback.sites[0].rules[0].requiresToken == false)

        var protectedPaths = config
        var disabledProtectedPath = api; disabledProtectedPath.id = "disabled-path"; disabledProtectedPath.enabled = false
        disabledProtectedPath.match.path = "/disabled"
        protectedPaths.sites[0].rules.append(disabledProtectedPath)
        let publicPaths = protectedPaths.applyingRuleDefaults()
        precondition(publicPaths.sites.flatMap(\.rules).filter { $0.kind == .path }.allSatisfy { !$0.requiresToken && $0.token.isEmpty && $0.authorizes(headers: [:]) })
        precondition(publicPaths.sites[0].rules[1] == console, "Application authentication and tokens stay unchanged")
        precondition(publicPaths.sites[0].rules[0].stripPrefix == api.stripPrefix)
        precondition(publicPaths.sites[0].rules[0].upstream == api.upstream)
        precondition(publicPaths.sites[0].rules.last?.enabled == false)
        precondition(protectedPaths.sites[0].rules[0] == api, "Original server snapshot is retained for the preview diff")
        let publicPathDocument = try CaddyProxyDocument(source: "# hako:caddy version=1\n# hako:managed-begin\n" + CaddyProxyDocument.managed(protectedPaths) + "# hako:managed-end\n")
        let publicPathPreview = try publicPathDocument.preview(publicPaths, scope: .full)
        precondition(!publicPathPreview.contains("fixture.a+b*value"))
        let appliedPublicPaths = try CaddyProxyDocument(source: publicPathPreview).configuration
        precondition(appliedPublicPaths.sites[0].rules.filter { $0.kind == .path }.allSatisfy { !$0.requiresToken })
        precondition(appliedPublicPaths.sites[0].rules.first { $0.kind == .service }?.token == console.token)
        precondition(publicPaths.applyingRuleDefaults() == publicPaths)

        var service = CaddyProxyRule.new(.service)
        service.id = "service"; service.name = "Qinglong"; service.service = "qinglong"; service.token = "fixture-token"
        service.upstream = .init(host: "qinglong", port: 5700)
        try service.validate()
        let generatedToken = CaddyProxyToken.generate()
        precondition(generatedToken.utf8.count == 64 && generatedToken.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) })
        var generatedRule = service
        generatedRule.token = generatedToken
        try generatedRule.validate()
        precondition(generatedRule.authorizes(headers: ["X-App-Id": service.service, "X-App-Token": generatedToken]))
        precondition(!generatedRule.authorizes(headers: ["X-App-Id": service.service, "X-App-Token": "wrong"]))
        let restoredRule = try JSONDecoder().decode(CaddyProxyRule.self, from: JSONEncoder().encode(generatedRule))
        precondition(restoredRule.token == generatedToken, "Generated token survives draft serialization without changing its format")
        var publicPath = CaddyProxyRule(id: "public-path", name: "Public", match: .init(pathMode: .prefix, path: "/foo"))
        let site = CaddyProxySite(id: "priority", name: "Priority", listen: ":18083", rules: [publicPath, service, api])
        let serviceHeaders = ["x-app-id": "qinglong", "x-app-token": "fixture-token"]
        precondition(site.selectedRule(path: "/foo", headers: serviceHeaders)?.id == "service", "Service wins even when path was earlier")
        precondition(service.authorizes(headers: serviceHeaders))
        precondition(!service.authorizes(headers: ["X-App-Id": "qinglong", "X-App-Token": "wrong"]))
        precondition(site.selectedRule(path: "/foo", headers: ["X-App-Id": "unknown"]) == nil, "Unknown Service must never reach public paths")
        precondition(site.selectedRule(path: "/foo", headers: ["x-aPP-iD": "qinglong"])?.id == service.id, "App ID Header names are case insensitive")
        precondition(CaddyProxySite(rules: [service]).selectedRule(path: "/foo", headers: ["X-Service": "qinglong"]) == nil, "Old Header names must not select an application")
        var legacy = service
        legacy.match.headers[legacy.match.headers.firstIndex { $0.name == "X-App-Id" }!].name = "X-Service"
        do { try legacy.validate(); fatalError("Old routing Header accepted") }
        catch let error as CaddyProxyError { precondition(error.message == "无法识别此规则配置。") }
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
        let trustedBlock = """
            servers :6000 {
                trusted_proxies static 192.0.2.3/32
                trusted_proxies_strict
                client_ip_headers X-Forwarded-For
            }
        """
        // Read a hand-edited file, rather than only testing generated fixtures.
        let generatedTrustedBlock = "\tservers \":6000\" {\n\t\ttrusted_proxies static 192.0.2.3/32\n\t\ttrusted_proxies_strict\n\t\tclient_ip_headers X-Forwarded-For\n\t}"
        precondition(!generated.contains("trusted_proxies"), "Unconfigured files must not gain trusted proxy settings")
        precondition(document.configuration.effectiveTrustedProxyServers.isEmpty)
        let expectedTrust = [CaddyTrustedProxyServer(listen: ":6000", ranges: ["192.0.2.3/32"], strict: true, clientIPHeaders: ["X-Forwarded-For"])]
        var configured = config; configured.trustedProxyServers = expectedTrust
        let explicitlyConfigured = try empty.generated(configured)
        precondition(explicitlyConfigured.contains(generatedTrustedBlock))
        let withTrusted = explicitlyConfigured.replacingOccurrences(of: generatedTrustedBlock, with: trustedBlock)
        let trustedDocument = try CaddyProxyDocument(source: withTrusted)
        precondition(trustedDocument.configuration.trustedProxyServers == expectedTrust)
        var manualTrust = CaddyTrustedProxyServer(listen: ":6000", ranges: ["192.0.2.3/32", "10.0.0.0/8", "2001:db8::/32"],
                                                  clientIPHeaders: ["X-Forwarded-For", "X-Real-IP"])
        try manualTrust.validate()
        for invalidRange in ["", "192.168.0.300/32", "192.0.2.3/33", "2001:db8::/129", "10.0.0.1/", "proxy.example.com", "10.0.0.1/8/9"] {
            manualTrust.ranges = [invalidRange]
            rejects { try manualTrust.validate() }
        }
        manualTrust.ranges = ["192.0.2.3/32"]; manualTrust.clientIPHeaders = ["X-Forwarded-For", "x-forwarded-for"]
        rejects { try manualTrust.validate() }
        let checkedTrust92 = try trustedDocument.preview(trustedDocument.configuration, scope: .full)
        precondition(checkedTrust92 == withTrusted)
        var editedTrust = trustedDocument.configuration
        editedTrust.sites[0].rules[0].name = "Renamed behind trusted proxy"
        editedTrust.sites[0].rules.removeLast()
        editedTrust.sites[1].rules.append(.init(id: "path-1", name: "Added", match: .init(pathMode: .exact, path: "/new")))
        let editedText = try trustedDocument.generated(editedTrust)
        let editedDocument = try CaddyProxyDocument(source: editedText)
        precondition(editedDocument.configuration == editedTrust)
        precondition(editedDocument.configuration.trustedProxyServers == expectedTrust, "Rule add/edit/delete must preserve listener, trust range, strict parsing and client IP headers")
        let checkedTrust101 = try trustedDocument.preview(editedTrust, scope: .full)
        precondition(checkedTrust101 == editedText)
        let encodedTrust = try JSONEncoder().encode(editedTrust)
        let checkedTrust103 = try JSONDecoder().decode(CaddyProxyConfiguration.self, from: encodedTrust)
        precondition(checkedTrust103 == editedTrust)
        // Ordering and caddy fmt whitespace are not configuration ownership.
        let reorderedTrust = withTrusted.replacingOccurrences(of: "trusted_proxies static 192.0.2.3/32\n        trusted_proxies_strict\n        client_ip_headers X-Forwarded-For", with: "client_ip_headers X-Forwarded-For\n        trusted_proxies_strict\n        trusted_proxies static 192.0.2.3/32")
        let checkedTrust106 = try CaddyProxyDocument(source: reorderedTrust).configuration
        precondition(checkedTrust106.trustedProxyServers == trustedDocument.configuration.trustedProxyServers)
        var overridden = editedTrust
        overridden.trustedProxyServers = [.init(listen: ":6007", ranges: ["192.168.0.9/32"], clientIPHeaders: ["X-Real-IP"])]
        overridden.globalOptions = nil
        let overrideFile = try trustedDocument.generated(overridden)
        let overrideDocument = try CaddyProxyDocument(source: overrideFile)
        var overrideRuleEdit = overrideDocument.configuration
        overrideRuleEdit.sites[0].rules[0].name = "Edited with manual override"
        let overrideAfterRuleEdit = try CaddyProxyDocument(source: overrideDocument.generated(overrideRuleEdit))
        precondition(overrideAfterRuleEdit.configuration.trustedProxyServers == overridden.trustedProxyServers, "Rule edits preserve explicitly configured trusted proxies")
        var resetDefaults = overridden; resetDefaults.trustedProxyServers = []
        let resetFile = try trustedDocument.generated(resetDefaults)
        let resetDocument = try CaddyProxyDocument(source: resetFile)
        precondition(resetDocument.configuration.effectiveTrustedProxyServers.isEmpty && !resetFile.contains("trusted_proxies"))
        let absentDocument = try CaddyProxyDocument(source: generated)
        let withDefaults = try absentDocument.generated(absentDocument.configuration)
        precondition(!withDefaults.contains("trusted_proxies"), "Saving a file without trusted proxies must leave them unconfigured")
        var multiTrust = editedTrust
        multiTrust.globalOptions = nil
        multiTrust.sites[0].listen = ":6000"; multiTrust.sites[1].listen = ":6001"
        multiTrust.trustedProxyServers! += [.init(listen: ":6001", ranges: ["2001:db8::/32", "10.0.0.0/8"], clientIPHeaders: ["X-Real-IP", "X-Forwarded-For"]), .init(ranges: ["private_ranges"])]
        let multiText = try trustedDocument.generated(multiTrust)
        let checkedTrust110 = try CaddyProxyDocument(source: multiText).configuration
        let equivalentTrust = try CaddyProxyDocument.sameConfiguration(checkedTrust110, multiTrust)
        precondition(equivalentTrust, "Multiple listener overrides, IPv6, default scope and omitted optional directives round trip")
        for replacement in ["unknown_option value", "trusted_proxies_strict unexpected", "trusted_proxies static", "trusted_proxies dynamic", "client_ip_headers", "trusted_proxies static 192.0.2.3/32\n        trusted_proxies static 10.0.0.0/8"] {
            let rawFile = withTrusted.replacingOccurrences(of: "trusted_proxies static 192.0.2.3/32", with: replacement)
            let rawDocument = try CaddyProxyDocument(source: rawFile)
            let preserved = try rawDocument.generated(rawDocument.configuration)
            precondition(preserved.contains(replacement), "Custom global options are retained; Caddy validates their semantics before apply")
        }
        let customGlobal = """
        {
            # Retain this comment and custom indentation.
            admin localhost:2020
            log {
                level DEBUG
            }
            servers ":18081" {
                timeouts {
                    read_header 10s
                }
            }
        }
        """
        var custom = document.configuration; custom.globalOptions = customGlobal
        let customText = try document.generated(custom)
        precondition(customText.contains(customGlobal), "The original global block is not regenerated or reformatted during rule edits")
        let customDocument = try CaddyProxyDocument(source: customText)
        precondition(customDocument.configuration.globalOptions == customGlobal)
        var customRuleEdit = customDocument.configuration; customRuleEdit.sites[0].rules[0].name = "Raw global retained"
        let changedCustom = try customDocument.generated(customRuleEdit)
        precondition(changedCustom.contains(customGlobal))
        let encodedCustom = try JSONEncoder().encode(customRuleEdit)
        let decodedCustom = try JSONDecoder().decode(CaddyProxyConfiguration.self, from: encodedCustom)
        precondition(decodedCustom.globalOptions == customGlobal)
        var formattedCustom = customRuleEdit; formattedCustom.globalOptions = customGlobal.replacingOccurrences(of: "    ", with: "\t")
        let sameFormattedCustom = try CaddyProxyDocument.sameConfiguration(customRuleEdit, formattedCustom)
        precondition(sameFormattedCustom, "Caddy formatting is checked by directive content")
        formattedCustom.globalOptions = customGlobal.replacingOccurrences(of: "level DEBUG", with: "level WARN")
        let differentCustom = try CaddyProxyDocument.sameConfiguration(customRuleEdit, formattedCustom)
        precondition(!differentCustom, "A changed global option must fail readback verification")
        for invalidGlobal in ["", "servers :6000 {\n}\n", "{\n}\n{\n}\n", "{\n", "{\n}\n:6000 {\n}\n"] {
            rejects { _ = try CaddyProxyDocument.validateGlobalOptions(invalidGlobal) }
        }
        let rereadGenerated = try document.generated(document.configuration)
        precondition(rereadGenerated == generated, "Directly parsed tables must regenerate without losing names, disabled rows or options")
        let regenerated = try document.generated(config)
        precondition(regenerated == generated, "Generation must be idempotent")
        precondition(generated.components(separatedBy: "(access_log)").count == 2)
        precondition(generated.components(separatedBy: "reverse_proxy ").count == 3, "One shared HTTP proxy per listener, not per service")
        precondition(!generated.contains("handle @r"))
        precondition(generated.components(separatedBy: "\tmap ").count == 5, "Only two routing maps per listener")
        precondition(!generated.contains("hako_spublic_backend"), "Request-local parameter names stay readable")
        precondition(generated.contains("map {path}") && generated.contains("(/|$)"))
        precondition(generated.contains("uri @strip_path strip_prefix") && generated.contains("{vars.prefix}"))
        precondition(generated.contains("map {header.X-App-Id}") && generated.contains("fixture.a+b*value"))
        precondition(!generated.contains("import access_log hako_spublic_rconsole"), "Disabled rules are absent from routing")
        precondition(generated.contains("request>headers>Authorization delete"))
        precondition(generated.contains("request>headers>Proxy-Authorization delete"))
        precondition(generated.contains("request>headers>Cookie delete"))
        precondition(generated.contains("resp_headers>Set-Cookie delete"), "Caddy's response fields are resp_headers")
        precondition(!generated.contains("request>headers>X-App-Id delete"))
        precondition(generated.contains("log_append <X-App-Id {header.X-App-Id}") && generated.contains("-X-App-Id"))
        precondition(!generated.contains("X-Service"), "Generated routing, logging and Header removal must all use X-App-Id")
        for key in ["hako_spublic_access", "hako_slan_access"] {
            precondition(generated.contains("import access_log " + key) && generated.contains("log_name " + key))
        }
        precondition(generated.components(separatedBy: "import access_log ").count == 3, "One access logger per listener, including failed requests")
        precondition(!generated.contains("log_name @") && !generated.contains("{rule}"))
        precondition(generated.contains("log_append <service {service}"))
        let preview = try document.preview(config)
        precondition(preview.contains("map {header.X-App-Id}") && !preview.contains("# hako:config "))
        precondition(preview.contains(CaddyProxyDocument.quote("fixture.a+b*value")), "Preview uses the real escaped Header value")
        precondition(!preview.contains("handwritten prefix") && !preview.contains("handwritten suffix"))
        let fullPreview = try document.preview(config, scope: .full)
        precondition(fullPreview.hasPrefix(empty.prefix) && fullPreview.hasSuffix(empty.suffix))
        precondition(!generated.contains("# hako:config "), "No encoded configuration is generated")
        precondition(generated.contains("# disabled"), "Disabled rows stay readable in the actual file")
        precondition(document.configuration.sites[0].rules.contains { !$0.enabled && $0.service == "console" })
        let handwritten = generated.replacingOccurrences(of: "127.0.0.1:8080", with: "192.168.0.9:9090").replacingOccurrences(of: "\tmap ", with: "  map ")
        let edited = try CaddyProxyDocument(source: handwritten)
        precondition(edited.configuration.sites[1].rules[0].upstream.host == "192.168.0.9" && edited.configuration.sites[1].rules[0].upstream.port == 9090, "Manual table changes are read directly")
        precondition(edited.original(scope: .full) == handwritten && edited.original(scope: .managed).contains("192.168.0.9:9090"))
        let unchangedPreview = try edited.preview(edited.configuration, scope: .full)
        precondition(unchangedPreview == handwritten, "Unedited rules must not invent formatting-only differences while Apply is disabled")
        let debugDocument = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "level INFO", with: "level DEBUG"))
        precondition(debugDocument.configuration.globalOptions?.contains("level DEBUG") == true)
        rejects { _ = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "request>headers>X-App-Token delete", with: "request>headers>X-Other delete")) }
        rejects { _ = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "respond @denied \"Unauthorized\" 401", with: "respond @denied \"Unauthorized\" 403")) }
        rejects { _ = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "# disabled", with: "# disabled malformed")) }
        rejects { _ = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "map {header.X-App-Id}", with: "map {header.Unknown}")) }
        rejects { _ = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "(/|$)", with: ".*")) }
        rejects { _ = try CaddyProxyDocument(source: generated.replacingOccurrences(of: "reverse_proxy {vars.backend}", with: "reverse_proxy {vars.backend} other:80")) }
        var secure = service; secure.upstream = .init(scheme: "https", host: "::1", port: 8443); secure.removeMatchHeaders = false
        var exactRewrite = api; exactRewrite.match.pathMode = .exact
        var disabledPath = literal; disabledPath.enabled = false
        var rootPath = api; rootPath.match.path = "/"; rootPath.stripPrefix = false
        for rules in [[], [secure], [rootPath], [api], [exactRewrite], [api, disabledPath, secure], [disabledPath, console]] as [[CaddyProxyRule]] {
            let value = CaddyProxyConfiguration(sites: [.init(id: "variants", name: "入口 名称", listen: ":18084", rules: rules)])
            let text = try empty.generated(value)
            let parsed = try CaddyProxyDocument(source: text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n"))
            let result = try parsed.generated(parsed.configuration)
            precondition(result.replacingOccurrences(of: "\r\n", with: "\n") == text.replacingOccurrences(of: "\r\n", with: "\n"), "HTTP/HTTPS, IPv6, root/exact/prefix, disabled-only, mixed removal and empty tables must round trip")
            precondition(parsed.configuration.sites[0].rules.filter { !$0.enabled }.count == rules.filter { !$0.enabled }.count)
        }
        let mixed = CaddyProxyConfiguration(sites: [.init(id: "mixed", name: "Mixed", listen: ":18084", rules: [api, secure])])
        let mixedDocument = try CaddyProxyDocument(source: empty.generated(mixed))
        precondition(mixedDocument.configuration.sites[0].rules.contains { !$0.removeMatchHeaders })
        let normalized = mixedDocument.configuration.applyingRuleDefaults()
        let normalizedSource = try mixedDocument.preview(normalized, scope: .full)
        precondition(!normalizedSource.contains("@strip_headers") && !normalizedSource.contains("{remove}"))
        let route = try CaddyMapParser.tree(normalizedSource).last!.children!.first { $0.words == ["route"] }!.children!
        let removal = route.firstIndex { $0.words == ["request_header", "-X-App-Id"] }!
        precondition(route[removal + 1].words == ["request_header", "-X-App-Token"])
        precondition(route[..<removal].contains { $0.words.starts(with: ["respond", "@denied"]) })
        precondition(route[..<removal].contains { $0.words.starts(with: ["log_append", "<X-App-Id"]) })
        precondition(route[(removal + 2)...].filter { $0.words.first == "reverse_proxy" }.count == 2)
        let rereadNormalized = try CaddyProxyDocument(source: normalizedSource)
        precondition(rereadNormalized.configuration.sites[0].rules.allSatisfy(\.removeMatchHeaders))
        let sorted = config.sites[0].rules.reversed()
        config.sites[0].rules = Array(sorted)
        config.sites[0].rules[config.sites[0].rules.firstIndex { $0.id == "console" }!].enabled = true
        let ordered = try document.generated(config)
        precondition(ordered.range(of: #"`~^/a\.b\+(/|$)`"#)!.lowerBound < ordered.range(of: #""~^/foo(/|$)""#)!.lowerBound, "Path priority stays in table order")
        let diff = CaddyProxyDiff.text(old: "keep\nold\ntail", new: "keep\nnew\ntail")
        precondition(diff.contains("− old") && diff.contains("+ new") && diff.contains("  tail"))
        let shownLines = CaddyProxyDiff.displayLines(diff, diff: true)
        precondition(shownLines.map(\.text) == ["keep", "old", "new", "tail"])
        precondition(shownLines.map(\.number) == [1, nil, 2, 3])
        precondition(shownLines.map(\.kind) == [.context, .removed, .added, .context])
        precondition(shownLines.map(\.sign) == ["", "−", "+", ""])
        let literalLines = CaddyProxyDiff.displayLines("+ literal-token\r\n  indent\r\n", diff: false)
        precondition(literalLines.map(\.text) == ["+ literal-token", "  indent", ""] && literalLines.allSatisfy { $0.kind == .context }, "Preview text must not be interpreted as a diff")
        let privateDiff = CaddyProxyDiff.text(old: "  token fixture-before", new: "  token fixture-after")
        precondition(CaddyProxyDiff.displayLines(privateDiff, diff: true).map(\.text) == ["  token fixture-before", "  token fixture-after"], "Token values and original indentation remain visible in differences")
        precondition(CaddyProxyDiff.displayLines("此范围内没有配置变化。", diff: true).first?.number == nil)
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

        let compactSource = generated.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        let compactDocument = try CaddyProxyDocument(source: compactSource)
        let canonicalManaged = document.original(scope: .managed)
        let samePreview = try CaddyProxyPreparedPreview(document: compactDocument, configuration: compactDocument.configuration,
            formattedOriginal: canonicalManaged, formattedProposed: canonicalManaged)
        precondition(!samePreview.hasChanges && samePreview.baseline == compactSource)
        precondition(samePreview.content(scope: .managed, difference: true) == "此范围内没有配置变化。", "Column padding must not appear as a rule change after both sides use the target formatter")
        var previewEdit = compactDocument.configuration
        let appIndex = previewEdit.sites[0].rules.firstIndex { $0.kind == .service }!
        previewEdit.sites[0].rules[appIndex].token = "literal  double  spaces"
        let canonicalEdit = try CaddyProxyDocument.managed(previewEdit)
        let editedPreview = try CaddyProxyPreparedPreview(document: compactDocument, configuration: previewEdit,
            formattedOriginal: canonicalManaged, formattedProposed: canonicalEdit)
        precondition(editedPreview.hasChanges)
        precondition(editedPreview.content(scope: .full, difference: false) == editedPreview.proposed)
        precondition(editedPreview.content(scope: .full, difference: true).contains("literal  double  spaces"))
        precondition(editedPreview.proposed.hasPrefix(compactDocument.prefix) && editedPreview.proposed.hasSuffix(compactDocument.suffix))
        precondition(editedPreview.matches(document: compactDocument, configuration: previewEdit))
        precondition(!editedPreview.matches(document: compactDocument, configuration: compactDocument.configuration))
        let externalDocument = try CaddyProxyDocument(source: compactSource + "\n# external change\n")
        precondition(!editedPreview.matches(document: externalDocument, configuration: previewEdit))
        rejects { _ = try CaddyProxyPreparedPreview(document: compactDocument, configuration: previewEdit,
            formattedOriginal: canonicalManaged, formattedProposed: canonicalEdit.replacingOccurrences(of: "literal  double  spaces", with: "literal double spaces")) }
        rejects { _ = try CaddyProxyPreparedPreview(document: compactDocument, configuration: previewEdit,
            formattedOriginal: canonicalManaged.replacingOccurrences(of: "fixture.a+b*value", with: "changed"), formattedProposed: canonicalEdit) }

        let details = try JSONDecoder().decode(ArcaneContainerDetails.self, from: Data(#"{"id":"caddy","mounts":[{"type":"bind","source":"/opt/docker/caddy/Caddyfile","destination":"/etc/caddy/Caddyfile","rw":true},{"type":"volume","destination":"/data","rw":true}]}"#.utf8))
        try CaddyProxyApply.checkMounts(details, workingDirectory: "/opt/docker/caddy")
        rejects { try CaddyProxyApply.checkMounts(details, workingDirectory: "/another/project") }

        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("hako-caddy-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let fake = fixture.appendingPathComponent("caddy")
        let fakeCaddy = """
        #!/bin/sh
        case "$1" in
          adapt)
            [ "$CADDY_TEST_FAIL" != adapt ] || exit 1
            if [ "$CADDY_TEST_FAIL" = changed ] && grep -q '# formatted' "$3"; then printf '{"changed":true}'; else printf '{}'; fi ;;
          fmt)
            [ "$CADDY_TEST_FAIL" != format ] || exit 1
            if [ "$CADDY_TEST_FAIL" = changed ]; then printf '\n# formatted\n' >> "$3"; fi ;;
          validate) [ "$CADDY_TEST_FAIL" != validate ] ;;
          reload) [ "$CADDY_TEST_FAIL" != reload ] ;;
          *) exit 2 ;;
        esac

        """
        try Data(fakeCaddy.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        for (name, failure, external, expected) in [("success", "", false, 0), ("conflict", "", true, 41), ("adapt", "adapt", false, 43), ("format-not-run", "format", false, 0), ("validate", "validate", false, 43), ("reload", "reload", false, 47)] {
            let dir = fixture.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("Caddyfile")
            try Data((external ? "external content" : original).utf8).write(to: file)
            let script = try CaddyProxyApply.script(baseline: original, proposed: generated, token: "test-" + name,
                config: file.path, backups: dir.appendingPathComponent("backups").path, lock: dir.appendingPathComponent("lock").path)
            precondition(!script.contains("caddy fmt"), "Apply must write the confirmed preview verbatim")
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
        for (name, expected) in [("", 0), ("format", 42)] {
            let command = try CaddyProxyFormatting.script(original: canonicalManaged, proposed: canonicalEdit)
            _ = try ArcaneCommandExecutor.script(command, token: "format-test", maxBytes: 900_000)
            precondition(!command.contains("reload") && !command.contains(CaddyProxyApply.configPath) && !command.contains(CaddyProxyApply.backupRoot))
            let task = Process(); task.executableURL = URL(fileURLWithPath: "/bin/sh"); task.arguments = ["-c", command]
            var env = ProcessInfo.processInfo.environment; env["PATH"] = fixture.path + ":" + (env["PATH"] ?? "/usr/bin:/bin"); env["CADDY_TEST_FAIL"] = name
            let output = Pipe(); task.standardOutput = output; task.environment = env
            try task.run(); let bytes = output.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
            precondition(task.terminationStatus == expected)
            if expected == 0 {
                let values = try CaddyProxyFormatting.decode(bytes)
                precondition(values.original == canonicalManaged && values.proposed == canonicalEdit, "Formatting transport must preserve whitespace inside credentials and Unicode")
                let preview = try CaddyProxyPreparedPreview(document: compactDocument, configuration: previewEdit,
                    formattedOriginal: values.original, formattedProposed: values.proposed)
                precondition(preview.proposed == editedPreview.proposed)
            } else { rejects { _ = try CaddyProxyFormatting.decode(bytes) } }
        }
        rejects { _ = try CaddyProxyFormatting.decode(Data(repeating: 65, count: CaddyProxyFormatting.maximumOutput + 1)) }
        rejects { _ = try CaddyProxyFormatting.decode(Data("HAKO_CADDY_FORMAT_BEGIN:\n!bad\nHAKO_CADDY_FORMAT_NEXT:\n\nHAKO_CADDY_FORMAT_END:".utf8)) }
        rejects { _ = try CaddyProxyFormatting.script(original: "", proposed: String(repeating: "x", count: 131_073)) }
        precondition(CaddyProxyApply.failure(47, token: "test").outcomeUnknown == true)
        precondition(CaddyProxyApply.failure(43, token: "test").outcomeUnknown != true)
        precondition(CaddyProxyApply.failure(42, token: "test").outcomeUnknown != true)
        if CommandLine.arguments.count > 2 {
            let input = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
            let formatted = try CaddyProxyDocument(source: input)
            let repeated = try CaddyProxyDocument(source: formatted.generated(formatted.configuration))
            precondition(repeated.configuration == formatted.configuration, "Native caddy fmt output remains directly editable")
            print("PASS: Native formatted Caddyfile readback")
        }
        if CommandLine.arguments.count > 1 { try Data(multiText.utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
        print("PASS: Service-first map selection, auth, public paths, ordering, boundaries, Token privacy, markers, external content, conflict and apply phases")
        var browser = config
        browser.sites[0].allowedBrowserOrigins = ["https://console.example.com", "https://admin.example.com:8443"]
        let browserText = try CaddyProxyDocument.managed(browser)
        precondition(browserText.contains("header Origin \"https://console.example.com\""))
        precondition(browserText.contains("header Access-Control-Request-Method *"))
        precondition(browserText.contains("header Origin \"https://admin.example.com:8443\""))
        precondition(!browserText.contains("\"https://console.example.com\" \"https://admin.example.com:8443\""), "Each Origin value needs its own header matcher")
        precondition(browserText.contains("Access-Control-Allow-Origin {header.Origin}"))
        precondition(!browserText.contains("@hako_"))
        precondition(browserText.contains("Access-Control-Allow-Methods {header.Access-Control-Request-Method}"))
        precondition(browserText.contains("Access-Control-Allow-Headers {header.Access-Control-Request-Headers}"))
        precondition(browserText.contains("respond \"\" 204"))
        precondition(!browserText.contains("path /workshop"), "Preflight applies to every upstream application")
        precondition(!browserText.contains("__hako_app"), "No routing hint in the URL")
        precondition(!browserText.contains("{method} != \"OPTIONS\""), "Ordinary OPTIONS still follows authentication")
        precondition(browserText.range(of: "handle @cors_preflight")!.lowerBound < browserText.range(of: "respond @denied")!.lowerBound)
        let parsedBrowser = try CaddyMapParser.configuration(browserText)
        precondition(parsedBrowser.sites[0].allowedBrowserOrigins == ["https://console.example.com", "https://admin.example.com:8443"])
        let repeatedBrowser = try CaddyProxyDocument.managed(parsedBrowser)
        precondition(repeatedBrowser == browserText)
        for invalid in ["*", "http://console.example.com", "https://console.example.com/", "https://console.example.com/path", "https://console.example.com?token=secret"] {
            browser.sites[0].allowedBrowserOrigins = [invalid]
            rejects { _ = try browser.validated() }
        }
        browser.sites[0].allowedBrowserOrigins = ["https://console.example.com", "https://console.example.com"]
        rejects { _ = try browser.validated() }
        browser.sites[0].allowedBrowserOrigins = []
        let disabledBrowserText = try CaddyProxyDocument.managed(browser)
        precondition(!disabledBrowserText.contains("@cors_"), "An empty origin list disables the CORS policy")
        if CommandLine.arguments.count > 1 { try Data(browserText.utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[1] + ".browser")) }
        print("PASS: Shared multi-origin preflight policy, exact configurable origin, all upstreams, unchanged authentication and editable Caddy roundtrip")
    }
}
