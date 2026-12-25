import Foundation

@main struct HakoApplicationOrderTests {
    static func main() {
        var order = HakoApplicationOrder(data: Data())
        precondition(order.applications(in: "IT", available: ["a", "b", "c"]) == ["a", "b", "c"])
        order.set(["c", "a", "b"], in: "IT")
        order.set(["fund", "crypto"], in: "finance")
        let restored = HakoApplicationOrder(data: order.data)
        precondition(restored.applications(in: "IT", available: ["a", "b", "c"]) == ["c", "a", "b"])
        precondition(restored.applications(in: "finance", available: ["crypto", "fund"]) == ["fund", "crypto"])
        precondition(restored.applications(in: "life", available: ["sports", "usage"]) == ["sports", "usage"])
        precondition(restored.applications(in: "IT", available: ["a", "c", "new"]) == ["c", "a", "new"])
        order.set(["b", "b", "crypto", "a"], in: "IT")
        precondition(order.applications(in: "IT", available: ["a", "b", "c"]) == ["b", "a", "c"])
        let favorites = HakoApplicationOrder.favoritesKey
        let available = ["a", "b", "fund", "crypto", "sports"]
        precondition(order.applications(in: favorites, available: available).isEmpty)
        order.set(["fund", "a", "sports", "fund", "missing"], in: favorites)
        var saved = HakoApplicationOrder(data: order.data)
        precondition(saved.applications(in: favorites, available: available + ["new"]) == ["fund", "a", "sports"])
        saved.set(["sports", "fund"], in: favorites)
        saved.set(["crypto", "fund"], in: "finance")
        let reordered = HakoApplicationOrder(data: saved.data)
        precondition(reordered.applications(in: favorites, available: available) == ["sports", "fund"])
        saved.set([], in: favorites)
        let cleared = HakoApplicationOrder(data: saved.data)
        precondition(cleared.applications(in: favorites, available: available).isEmpty)
        precondition(cleared.applications(in: "finance", available: ["fund", "crypto"]) == ["crypto", "fund"])
        print("PASS: favorites are opt-in, ordered independently, deduplicated and removable")
        print("PASS: per-category order persists independently and contains every available application exactly once")
    }
}
