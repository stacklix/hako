import Foundation

@main struct CaddyImportTests {
    static func main() throws {
        func rejects(_ source: String, file: StaticString = #fileID, line: UInt = #line) {
            do { _ = try CaddyFileImporter.plan(source: source); fatalError("Unsafe import accepted", file: file, line: line) }
            catch is CaddyProxyError { }
            catch { fatalError("Unexpected parser error", file: file, line: line) }
        }
        let logs = """
        {
            log {
                level INFO
            }
        }
        (access_log) {
            log {args[0]} {
                no_hostname
                output file /data/logs/{args[0]}.log {
                    mode 0644
                    roll_size 20mb
                    roll_keep 5
                    roll_keep_for 168h
                }
                format filter {
                    wrap json
                    fields {
                        request>headers>X-App-Token delete
                    }
                }
            }
        }

        """
        let site = """
        api.example.com {
            import access_log original
            @api {
                path /api /api/*
                header X-App-Token "fixture-secret"
            }
            route {
                handle @api {
                    log_name original
                    uri strip_prefix /api
                    request_header -X-App-Token
                    reverse_proxy http://127.0.0.1:8080
                }
                handle {
                    reverse_proxy https://backend.example.com:443
                }
            }
        }

        """
        let retained = """
        # Keep these hand-written bytes, including quoted braces.
        static.example.com {
            root * /srv
            respond "literal { brace } # not a comment" 200
        }

        """.replacingOccurrences(of: "\n", with: "\r\n")
        let trustedBlock = """
            servers :6000 {
                trusted_proxies static 192.0.2.3/32
                trusted_proxies_strict
                client_ip_headers X-Forwarded-For
            }
        """
        let trustLogs = logs.replacingOccurrences(of: "    log {\n        level INFO\n    }", with: "    log {\n        level INFO\n    }\n" + trustedBlock)
        let trustPlan = try CaddyFileImporter.plan(source: trustLogs + site + retained)
        let importedTrustFile = try trustPlan.proposed
        let trustDoc = try CaddyProxyDocument(source: importedTrustFile)
        let expectedTrust = [CaddyTrustedProxyServer(listen: ":6000", ranges: ["192.0.2.3/32"], strict: true, clientIPHeaders: ["X-Forwarded-For"])]
        precondition(trustDoc.configuration.trustedProxyServers == expectedTrust)
        var trustEdit = trustDoc.configuration
        trustEdit.sites[0].rules[0].name = "Renamed path"
        let checkedTrust78 = try CaddyProxyDocument(source: trustDoc.generated(trustEdit)).configuration.trustedProxyServers
        precondition(checkedTrust78 == expectedTrust)
        let mapTrustImport = try CaddyFileImporter.plan(source: CaddyProxyDocument.managed(trustEdit))
        precondition(mapTrustImport.configuration.trustedProxyServers == expectedTrust, "Both direct reverse_proxy and map imports retain server overrides")
        for customSource in [trustLogs.replacingOccurrences(of: "trusted_proxies_strict", with: "unknown_setting"),
                             trustLogs.replacingOccurrences(of: trustedBlock, with: trustedBlock + "\n" + trustedBlock)] {
            let rawPlan = try CaddyFileImporter.plan(source: customSource + site)
            let rawProposed = try rawPlan.proposed
            precondition(rawPlan.configuration.globalOptions.map { rawProposed.contains($0) } == true,
                         "Import retains raw server directives; their semantics are checked by Caddy before apply")
        }
        let source = logs + site + retained
        let plan = try CaddyFileImporter.plan(source: source)
        precondition(plan.configuration.sites.count == 1 && plan.ruleCount == 2)
        let first = plan.configuration.sites[0].rules[0]
        precondition(first.match.pathMode == .prefix && first.match.path == "/api")
        precondition(first.match.headers.isEmpty && first.authorizes(headers: [:]))
        precondition(plan.notices.contains { $0.contains("路径规则无需 Token") })
        precondition(first.stripPrefix && first.removeMatchHeaders)
        precondition(plan.configuration.sites[0].rules[1].match.pathMode == .any)
        precondition(plan.configuration.sites[0].rules[1].upstream.scheme == "https")
        precondition(plan.document.source == source, "Conflict baseline must remain the exact original file")
        let proposed = try plan.proposed
        let importPreview = try CaddyProxyPreparedPreview(document: plan.document, configuration: plan.configuration,
            formattedOriginal: "", formattedProposed: CaddyProxyDocument.managed(plan.configuration))
        precondition(importPreview.hasChanges && importPreview.baseline == source)
        precondition(importPreview.proposed.contains(retained), "Formatting preserves handwritten blocks byte for byte")
        precondition(importPreview.content(scope: .full, difference: false) == importPreview.proposed)
        precondition(!proposed.contains("fixture-secret"), "Imported paths must not retain token credentials")
        precondition(proposed.contains(retained), "Unsupported blocks must retain original CRLF and quoted content")
        precondition(proposed.components(separatedBy: "(access_log)").count == 2, "No duplicate log snippets")
        precondition(!proposed.contains("import access_log original"))
        precondition(proposed.contains("request>headers>X-App-Token delete"))
        let reread = try CaddyProxyDocument(source: proposed)
        let regenerated = try reread.generated(reread.configuration)
        precondition(regenerated == proposed, "Imported Caddyfile must be directly editable without a separate configuration copy")
        let mapSource = try CaddyProxyDocument.managed(plan.configuration)
        let mapImport = try CaddyFileImporter.plan(source: mapSource)
        let mapFile = try mapImport.proposed
        let mapDocument = try CaddyProxyDocument(source: mapFile)
        precondition(mapDocument.configuration.sites.count == plan.configuration.sites.count && mapImport.ruleCount == plan.ruleCount)
        precondition(!mapFile.contains("# hako:config "))
        precondition(plan.retained.count == 1 && !plan.notices.isEmpty)
        let preview = try plan.document.preview(plan.configuration, scope: .full)
        precondition(!preview.contains("fixture-secret") && !preview.contains("# hako:config "))
        let diff = CaddyProxyDiff.text(old: source, new: preview)
        precondition(diff.contains("fixture-secret") && diff.contains("# hako:managed-begin"))
        rejects(proposed)
        let customGlobalPlan = try CaddyFileImporter.plan(source: logs.replacingOccurrences(of: "level INFO", with: "level DEBUG") + site)
        let customGlobalSource = try customGlobalPlan.proposed
        precondition(customGlobalSource.contains("level DEBUG"), "Import preserves custom global options")
        rejects(logs.replacingOccurrences(of: "X-App-Token delete", with: "X-Private delete") + site)
        rejects("import /private/*.caddy\n" + site)
        rejects("# hako:caddy version=2\n" + site)
        rejects("# hako:managed-begin\n" + site)
        rejects("api.example.com {\n reverse_proxy localhost:8080\n")
        rejects("api.example.com {\n respond <<EOF\nsecret\nEOF\n}\n")
        rejects("api.example.com {\n @auth {\n header X-App-Token \"unterminated\n}\n}\n")
        let simple = "app.example.com {\n reverse_proxy 127.0.0.1:9000\n}\n"
        let simplePlan = try CaddyFileImporter.plan(source: simple)
        precondition(simplePlan.configuration.sites[0].rules[0].match.pathMode == .any)
        precondition(simplePlan.notices.contains { $0.contains("转发请求会移除 X-App-Id 和 X-App-Token") })
        let simpleProposed = try simplePlan.proposed
        precondition(simpleProposed.contains("request_header -X-App-Id") && simpleProposed.contains("request_header -X-App-Token"))
        let appID = """
        app-id.example.com {
            @app {
                header X-App-Id qinglong
                header X-App-Token fixture-app-token
            }
            route {
                handle @app {
                    request_header -X-App-Id
                    request_header -X-App-Token
                    reverse_proxy qinglong:5700
                }
                handle {
                    respond "Unauthorized" 401
                }
            }
        }

        """
        let appPlan = try CaddyFileImporter.plan(source: appID)
        let appRule = appPlan.configuration.sites[0].rules[0]
        precondition(appRule.kind == .service && appRule.service == "qinglong" && appRule.removeMatchHeaders)
        precondition(appRule.requiresToken && appRule.token == "fixture-app-token")
        let appSource = try appPlan.proposed
        precondition(appSource.contains("map {header.X-App-Id}") && !appSource.contains("X-Service"))
        let oldHeader = appID.replacingOccurrences(of: "X-App-Id", with: "X-Service")
        do { _ = try CaddyFileImporter.plan(source: oldHeader); fatalError("Old Header automatically imported") }
        catch let error as CaddyProxyError { precondition(!error.message.contains("X-Service") && !error.message.contains("请手动")) }
        let retainedOld = try CaddyFileImporter.plan(source: simple + oldHeader)
        let retainedSource = try retainedOld.proposed
        precondition(retainedOld.configuration.sites.count == 1 && retainedSource.contains(oldHeader), "Unsupported old Header blocks remain untouched")
        let exact = try CaddyFileImporter.plan(source: "exact.example.com {\n handle /foo/ {\n reverse_proxy localhost:8080\n }\n}\n")
        precondition(exact.configuration.sites[0].rules[0].match.pathMode == .exact && exact.configuration.sites[0].rules[0].match.path == "/foo/")
        for prefix in [CaddyProxyDocument.marker + "\n", CaddyProxyDocument.marker + "\n" + CaddyProxyDocument.begin + "\n" + CaddyProxyDocument.end + "\n"] {
            let marked = try CaddyFileImporter.plan(source: prefix + simple)
            precondition(marked.configuration.sites.count == 1)
        }
        let pathOnly = "path.example.com {\n handle_path /api/* {\n reverse_proxy localhost:8080\n }\n handle {\n respond \"Unauthorized\" 401\n }\n}\n"
        let pathPlan = try CaddyFileImporter.plan(source: pathOnly)
        precondition(pathPlan.configuration.sites[0].rules[0].stripPrefix)
        precondition(pathPlan.notices.contains { $0.contains("额外匹配") }, "Boundary changes must be disclosed")
        let unsupported = "other.example.com {\n handle /foo* {\n reverse_proxy localhost:8080\n }\n}\n"
        let partial = try CaddyFileImporter.plan(source: simple + unsupported)
        precondition(partial.configuration.sites.count == 1 && partial.retained.count == 1)
        let partialSource = try partial.proposed
        precondition(partialSource.contains(unsupported))
        let sorting = "sort.example.com {\n handle /a/* {\n reverse_proxy localhost:8080\n }\n handle /a/b/* {\n reverse_proxy localhost:9000\n }\n}\n"
        rejects(sorting)
        let regex = site.replacingOccurrences(of: "header X-App-Token \"fixture-secret\"", with: "header_regexp X-App-Token ^fixture$")
        let regexPlan = try CaddyFileImporter.plan(source: simple + regex)
        precondition(regexPlan.configuration.sites.count == 1 && regexPlan.retained.count == 1)
        if CommandLine.arguments.count > 1 { try Data(proposed.utf8).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
        print("PASS: Caddy import ownership, whole-site retention, paths/headers/upstreams, ordering, privacy, markers, preview and original-file baseline")
    }
}
