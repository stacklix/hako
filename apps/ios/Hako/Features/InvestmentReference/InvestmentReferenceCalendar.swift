import Foundation

struct ReferenceEvent: Identifiable, Sendable {
    let id: String
    let day: String
    let time: String
    let title: String
    let detail: String
    let source: String
    let related: Bool
}

enum ReferenceCalendar {
    static func events(snapshots: [String: ReferenceSnapshot], watch: [ReferenceWatch], now: Date = .now) -> [ReferenceEvent] {
        let first = ReferenceFormatting.day(now), last = ReferenceFormatting.day(now.addingTimeInterval(21 * 86400))
        var result: [String: ReferenceEvent] = [:]
        func insert(day: String?, time: String, title: String, detail: String, source: String, related: Bool, identity: String) {
            guard let day, day.count == 8, day.allSatisfy(\.isNumber), day >= first, day <= last else { return }
            let id = identity + "|" + day
            result[id] = .init(id: id, day: day, time: time, title: title, detail: detail, source: source, related: related)
        }
        for country in ["中国", "美国"] {
            guard let snapshot = snapshots["macro-" + country] else { continue }
            for row in snapshot.rows {
                guard let event = row["event"]?.text else { continue }
                let time = row["time"]?.text ?? "时间待公布"
                let detail = "实际 " + (row["value"]?.text ?? "待公布") + " · 预期 " + (row["fore_value"]?.text ?? "—") + " · 前值 " + (row["pre_value"]?.text ?? "—")
                insert(day: row["date"]?.text, time: time, title: country + " · " + event, detail: detail, source: snapshot.source,
                    related: false, identity: country + "|" + event + "|" + time)
            }
        }
        for item in watch where item.market == "A" {
            if let snapshot = snapshots[item.quoteID + "-dividend"] {
                for row in snapshot.rows where row["div_proc"]?.text == "实施" {
                    for (key, title) in [("record_date", "股权登记日"), ("ex_date", "除息日"), ("pay_date", "派息日")] {
                        insert(day: row[key]?.text, time: "全天", title: item.name + " · " + title,
                            detail: item.symbol + " · 已实施公告", source: snapshot.source, related: true, identity: item.symbol + "|" + key)
                    }
                }
            }
            for (key, snapshot) in snapshots where key.hasPrefix(item.quoteID + "-disclosure-") {
                for row in snapshot.rows {
                    let actual = row["actual_date"]?.text
                    insert(day: actual ?? row["pre_date"]?.text, time: "时间待公布", title: item.name + " · " + (actual == nil ? "预计披露财报" : "财报披露"),
                        detail: "报告期 " + ReferenceFormatting.date(row["end_date"]?.text), source: snapshot.source, related: true,
                        identity: item.symbol + "|" + (row["end_date"]?.text ?? "") + "|report")
                }
            }
        }
        return result.values.sorted { $0.day == $1.day ? ($0.time == $1.time ? $0.title < $1.title : $0.time < $1.time) : $0.day < $1.day }
    }
}
