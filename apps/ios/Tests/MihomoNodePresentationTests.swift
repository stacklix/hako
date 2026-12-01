import Foundation

enum MihomoNodePresentationChecks {
    static func run() {
        func proxy(_ delay: Int?) -> MihomoJSON {
            .object(["history": .array(delay.map { [.object(["delay": .number(Double($0))])] } ?? [])])
        }
        precondition(MihomoNodeLatency(proxy: nil).band == .untested)
        precondition(MihomoNodeLatency(proxy: proxy(nil)).text == "未测试")
        precondition(MihomoNodeLatency(proxy: proxy(-1)).band == .untested)
        precondition(MihomoNodeLatency(proxy: proxy(0)).band == .timeout)
        precondition(MihomoNodeLatency(proxy: proxy(0)).text == "超时")
        precondition(MihomoNodeLatency(proxy: proxy(149)).band == .fast)
        precondition(MihomoNodeLatency(proxy: proxy(150)).band == .medium)
        precondition(MihomoNodeLatency(proxy: proxy(300)).band == .medium)
        precondition(MihomoNodeLatency(proxy: proxy(301)).band == .slow)
        precondition(MihomoNodeLatency(proxy: proxy(150)).text == "150 ms")
        let latest: MihomoJSON = .object(["history": .array([.object(["delay": .number(40)]), .object(["delay": .number(0)])])])
        precondition(MihomoNodeLatency(proxy: latest).band == .timeout)
        let nodes = ["slow": proxy(600), "tie-b": proxy(40), "tie-a": proxy(40), "fast": proxy(20), "unavailable": proxy(0)]
        let original = ["unavailable", "slow", "tie-b", "tie-a", "fast", "missing"]
        precondition(MihomoNodePresentation.ordered(original, selected: "slow", byDelay: false, proxies: nodes) == ["slow", "unavailable", "tie-b", "tie-a", "fast", "missing"])
        precondition(MihomoNodePresentation.ordered(original, selected: "slow", byDelay: true, proxies: nodes) == ["slow", "fast", "tie-b", "tie-a", "unavailable", "missing"])
        precondition(MihomoNodePresentation.ordered(["fast", "", "fast"], selected: "other", byDelay: false, proxies: nodes) == ["fast"])
        precondition(MihomoNodePresentation.ordered([], selected: "slow", byDelay: true, proxies: nodes).isEmpty)
        precondition(MihomoNodePresentation.typeTitle("URLTest") == "自动测速")
        let rules: [MihomoJSON] = [.fields(["type": "Domain"]), .fields(["type": "DomainSuffix"]), .fields(["type": "RuleSet"]), .fields(["type": "Match", "proxy": "Fallback"])]
        precondition(MihomoRouting.summaryIndices(rules) == [0, 1, 3])
        precondition(MihomoRouting.summaryIndices(Array(rules.prefix(3))) == [0, 1, 2])
        precondition(MihomoRouting.summaryIndices([rules.last!]) == [0])
        precondition(MihomoRouting.summaryIndices([]).isEmpty)
        precondition(MihomoRouting.fallbackTarget(rules) == "Fallback")
        print("Mihomo node list: delay thresholds, latest failure, stable selected-first sorting, missing records, duplicate protection and ordered rule preview passed")
    }
}
