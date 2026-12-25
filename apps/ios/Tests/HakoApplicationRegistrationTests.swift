import Foundation
import CryptoKit

@main struct HakoApplicationRegistrationTests {
    @MainActor static func main() async throws {
        let expected: [[HakoApplications.Application]] = [
            [.codeWorkshop, .handyTools, .globalProxy], [.headplane, .router, .qinglong, .mihomo, .victoriaLogs, .cloudServers, .containers, .devices],
            [.investment, .investmentReference, .crypto, .stockTrade], [.sports, .usage, .notebook, .compass]
        ]
        for (category, applications) in zip(HakoApplications.Category.allCases, expected) {
            precondition(category.applications == applications, "Existing home categories/order must remain stable")
            for application in applications {
                precondition(!application.subtitle.isEmpty && application.icon != nil)
                _ = application.destination
            }
        }
        let visible = HakoApplications.modules.compactMap(\.application)
        precondition(visible.count == 19 && Set(visible).count == 19)
        precondition(HakoApplications.Application.compass.icon == .asset("CompassIcon"))
        precondition(HakoApplications.pins.routes[HakoApplications.Application.compass.rawValue] == ["main"])
        precondition(HakoApplications.Application.qinglong.icon == .asset("QinglongIcon"))
        let gitHubTargets = HakoApplications.gitHubTargets
        precondition(Set(gitHubTargets) == [.sports, .usage, .crypto, .notebook])
        let shared = GitHubRepositoryOption(id: "one", fullName: "example/logs", branch: "main", isPrivate: false)
        let archive = GitHubRepositoryOption(id: "two", fullName: "example/archive", branch: "main", isPrivate: true)
        let selectors: [GitHubSelection] = [.usage, .sports, .crypto, .notebook]
        precondition(Set(selectors.map(\.target)) == Set(gitHubTargets))
        precondition(selectors.allSatisfy { $0.accepts(archive) })
        precondition(Set(selectors.filter { $0.accepts(shared) }.map(\.target)) == [.sports, .usage])
        precondition(GitHubSelection.crypto.selectableRepositories([shared, archive]) == [archive])
        let shortcuts = HakoShortcutRegistry()
        HakoApplications.registerShortcuts(in: shortcuts)
        precondition(shortcuts.calls == ["investment", "crypto", "usage"])
        precondition(HakoApplications.pins.calls == ["workshop", "arcane"])
        precondition(HakoApplications.pins.calls.count == 2, "Cached registrations must not run twice")
        let tools = HandyTool.all.map(\.page)
        let owner = HakoApplications.Application.handyTools
        precondition(owner.rawValue == "随手工具" && owner.title == owner.rawValue)
        precondition(owner.icon == .asset("HandyToolsIcon"))
        precondition(HakoApplications.pins.routes[owner.rawValue] == tools.map(\.route))
        precondition(Set(tools.map(\.route)).isSuperset(of: ["randomString", "qrScanner", "qrGenerator", "rsaKeys"]))
        precondition(tools.allSatisfy { $0.applicationID == owner.rawValue && $0.parameters.isEmpty })
        var pins = HakoPinnedPages()
        for page in tools { pins.pin(page); pins.pin(page) }
        let restored = HakoPinnedPages(data: try pins.encoded())
        precondition(restored.pages == Array(tools.reversed()))
        pins.remove([tools[0].id])
        precondition(pins.pages == Array(tools.dropFirst().reversed()))
        precondition(!HakoApplications.pins.collectionIDs.contains("clipboard"), "Clipboard history must not appear in quick access")
        let notice = WorkshopPushNotice(["type": "workshop_terminal", "notificationId": "fixture-notice",
            "computerId": "fixture-computer", "operationId": UUID().uuidString])!
        precondition(HakoApplications.notifications.isViewing(notice, for: .codeWorkshop))
        precondition(!HakoApplications.notifications.isViewing(notice, for: .builds))
        precondition(FinanceMonitorStore.shared.refreshes == 0, "Remote registration must remain lazy")
        await HakoApplications.remoteNotifications.receive(.investmentReference)
        precondition(FinanceMonitorStore.shared.refreshes == 1)
        HakoApplications.remoteNotifications.open(.investmentReference, id: "finance-event")
        precondition(FinanceMonitorStore.shared.requestedEventID == "finance-event" && FinanceMonitorStore.shared.openNotifications)
        await HakoApplications.remoteNotifications.receive(.builds)
        precondition(FinanceMonitorStore.shared.refreshes == 1, "Unrelated notifications must not refresh financial data")
        await HakoApplications.processShareReceipts()
        precondition(InvestmentShareRequests.shared.refreshes == 1, "Share receipts must reach the owning application")
        await HakoApplications.enteredForeground()
        precondition(GlobalProxyStore.shared.foregroundRefreshes == 1)
        await HakoApplications.enteredForeground()
        precondition(GlobalProxyStore.shared.foregroundRefreshes == 2, "Foreground actions must register once and run on every activation")
        let cloud = HakoCloudSettings()
        HakoApplications.registerBackupScopes(in: cloud)
        let expectedScopes = WorkshopBackup.scopes + InvestmentBackup.scopes + FinanceDataBackup.scopes
        precondition(cloud.scopes == expectedScopes, "Unexpected backup registration order: \(cloud.scopes)")
        _ = HakoApplications.webhookSettings()
        let definitions = try HakoTokenMetadata.load(declarations: HakoApplications.credentialDeclarations)
        try verifyExistingRecords(definitions)
        try verifyIndividualFields(definitions)
        precondition(definitions.count == 7)
        for definition in definitions { precondition(HakoApplications.credentialValidators.supports(definition), definition.id) }
        precondition(HakoApplications.credentialValidators.identifiers.count == 7)
        try await providers()
        print("Application composition: 19 pages, order/icons, capabilities, credential declarations and saved values with refreshed associations passed")
    }

    private static func verifyIndividualFields(_ definitions: [HakoTokenDefinition]) throws {
        let storage = ExistingTokenStorage()
        let vault = HakoTokenVault(storage: storage, definitions: { definitions })
        for definition in definitions {
            let empty = try vault.read(definition.id).values
            for field in definition.fields {
                var values = empty
                values[field.key] = "fixture"
                try vault.save(values, for: definition.id)
                precondition(try! vault.read(definition.id).values == values)
                try vault.saveKey(field.key, value: "")
                precondition(try! vault.read(definition.id).values == empty)
            }
        }
    }

    private static func verifyExistingRecords(_ definitions: [HakoTokenDefinition]) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let records = try JSONDecoder().decode([HakoTokenVault.Record].self, from: data)
        let storage = ExistingTokenStorage()
        for record in records { storage.items[record.id] = try JSONEncoder().encode(record) }
        let before = storage.items
        let vault = HakoTokenVault(storage: storage, definitions: { definitions })
        precondition(definitions.count == records.count + 1)
        let longbridge = try vault.definition(containing: "longbridge.app-key")
        precondition(Set(longbridge.fields.map(\.key)) == LongbridgeRequest.keys)
        precondition(Set(longbridge.applicationIDs) == ["investment", "investment-reference"])
        let empty = try vault.read(longbridge.id)
        precondition(empty.values.values.allSatisfy(\.isEmpty) && storage.items == before)
        var changed = Set<String>()
        for record in records {
            let definition = definitions.first { $0.id == record.id }!
            var expected = record
            expected.title = definition.title
            expected.fields = definition.fields
            expected.applications = definition.applications
            expected.applicationIDs = definition.applicationIDs
            if expected != record { changed.insert(record.id) }
            let read = try vault.read(record.id)
            precondition(read == expected, "Saved values and origin must survive declaration metadata refresh")
            let persisted = try JSONDecoder().decode(HakoTokenVault.Record.self, from: storage.items[record.id]!)
            precondition(persisted == expected,
                         "Updated associations must be persisted with the saved values")
            if expected == record { precondition(storage.items[record.id] == before[record.id]) }
            for (key, value) in record.values { precondition(try! vault.readKey(key) == value) }
        }
        precondition(changed == Set(["tushare.token", "twelve-data.api-key"]),
                     "Only credentials shared with Investment Reference should gain associations")
        precondition(storage.writes == changed.count && storage.items.count == before.count,
                     "Each changed association must be saved once without creating extra credentials")
        let refreshed = storage.items
        for record in records { _ = try vault.read(record.id) }
        precondition(storage.items == refreshed && storage.writes == changed.count,
                     "Reading refreshed credentials again must not write them repeatedly")
    }

    private static func providers() async throws {
        let now = Date(timeIntervalSince1970: 0)
        let credentials = Dictionary(uniqueKeysWithValues: LongbridgeRequest.keys.map { ($0, "fixture") })
        let bridge = try await LongbridgeCredentialValidator.check(credentials) { request, _, _ in
            precondition(request.httpMethod == "POST" && request.url?.path == "/v1/quote/quotes")
            precondition(request.value(forHTTPHeaderField: "X-Papertrading") == "true")
            precondition(request.value(forHTTPHeaderField: "X-Api-Signature")?.hasPrefix("HMAC-SHA256 ") == true)
            return .init(status: 200, body: ["code": 0, "data": ["secu_quote": [["symbol": "700.HK"]]]])
        }
        precondition(bridge.status == .passed)
        let tushare = try await TushareCredentialValidator.check(["tushare.token": "fixture-token"], now: now) { request, values, _ in
            precondition(request.httpMethod == "POST" && request.url?.host == "api.tushare.pro")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["token"] as? String == values["tushare.token"] && body["api_name"] as? String == "trade_cal")
            precondition((body["params"] as? [String: String])?["start_date"] == "19691231")
            return .init(status: 200, body: ["code": 0, "data": ["fields": ["cal_date"], "items": [["19691231"]]]])
        }
        precondition(tushare.status == .passed)
        let noPermission = try await TushareCredentialValidator.check(["tushare.token": "fixture-token"]) { _, _, _ in
            .init(status: 200, body: ["code": 2002])
        }
        precondition(noPermission.status == .permissionDenied)
        let twelve = try await TwelveDataCredentialValidator.check(["twelve-data.api-key": "K+&"]) { request, _, _ in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            precondition(query.first { $0.name == "apikey" }?.value == "K+&")
            return .init(status: 200, body: ["current_usage": 0, "plan_limit": 800])
        }
        precondition(twelve.status == .passed)
        let rateLimited = try await TwelveDataCredentialValidator.check(["twelve-data.api-key": "key"]) { _, _, _ in .init(status: 200, body: ["code": 429]) }
        precondition(rateLimited.status == .rateLimited)
        let htx = try await HTXCredentialValidator.check(["htx.api-key": "K+&", "htx.secret-key": "secret"], now: now) { request, _, _ in
            precondition(request.httpMethod == "GET" && request.url?.path == "/v1/account/accounts")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let canonical = "GET\napi.huobi.pro\n/v1/account/accounts\nAccessKeyId=K%2B%26&SignatureMethod=HmacSHA256&SignatureVersion=2&Timestamp=1970-01-01T00%3A00%3A00"
            let signature = Data(HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: SymmetricKey(data: Data("secret".utf8)))).base64EncodedString()
            precondition(query.first { $0.name == "Signature" }?.value == signature)
            return .init(status: 200, body: ["status": "ok", "data": []])
        }
        precondition(htx.status == .passed)
        let binance = try await BinanceCredentialValidator.check(["binance.api-key": "key", "binance.secret-key": "secret"], now: now) { request, _, _ in
            precondition(request.httpMethod == "GET" && request.url?.path == "/sapi/v1/account/apiRestrictions")
            precondition(request.value(forHTTPHeaderField: "X-MBX-APIKEY") == "key")
            let expected = HMAC<SHA256>.authenticationCode(for: Data("recvWindow=10000&timestamp=0".utf8), using: SymmetricKey(data: Data("secret".utf8)))
                .map { String(format: "%02x", $0) }.joined()
            precondition(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "signature" }?.value == expected)
            return .init(status: 200, body: ["enableReading": true])
        }
        precondition(binance.status == .passed)
        let clockError = try await BinanceCredentialValidator.check(["binance.api-key": "key", "binance.secret-key": "secret"]) { _, _, _ in .init(status: 400, body: ["code": -1021]) }
        precondition(clockError.status == .unavailable)
        var calls = 0
        let anonymous = try await TronscanCredentialValidator.check(["tronscan.api-key": "abc-123"]) { _, _, _ in
            calls += 1; return .init(status: 200, body: ["data": []])
        }
        precondition(calls == 2 && anonymous.status == .unavailable, "An anonymous success cannot verify a key")
        calls = 0
        let tron = try await TronscanCredentialValidator.check(["tronscan.api-key": "abc-123"]) { request, values, _ in
            calls += 1
            precondition(request.value(forHTTPHeaderField: "TRON-PRO-API-KEY") == values["tronscan.api-key"])
            if calls == 1 { return .init(status: 200, body: ["data": []]) }
            precondition(values["tronscan.api-key"] != "abc-123" && values["tronscan.api-key"]?.count == 7)
            return .init(status: 401, body: [:])
        }
        precondition(tron.status == .passed)
        let moralis = try await MoralisCredentialValidator.check(["moralis.api-key": "key"]) { request, _, _ in
            precondition(request.value(forHTTPHeaderField: "X-API-Key") == "key")
            return .init(status: 200, body: ["result": []])
        }
        precondition(moralis.status == .passed)
        print("Credential providers: Tushare/Twelve checks, HTX/Binance signatures, permissions/rate/time errors and TRONSCAN control passed")
    }
}

private final class ExistingTokenStorage: SecretStorage {
    var items: [String: Data] = [:]
    var writes = 0
    func read(account: String) throws -> Data? { items[account] }
    func save(_ data: Data, account: String, accessibility: SecretAccessibility) throws { writes += 1; items[account] = data }
    func delete(account: String) throws { items[account] = nil }
    func accounts() throws -> [String] { Array(items.keys) }
}
