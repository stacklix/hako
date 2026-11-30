import Foundation

struct RouterRequestInterface: Codable, Equatable, Sendable {
    let id: String
    let title: String
    static let login = Self(id: "login", title: "管理员登录")
    static let snapshot = Self(id: "read.snapshot", title: "设备与绑定状态")
    static let bindingAdd = Self(id: "binding.add", title: "新增 IP/MAC 绑定")
    static let bindingSet = Self(id: "binding.set", title: "修改 IP/MAC 绑定")
    static let bindingDelete = Self(id: "binding.delete", title: "删除 IP/MAC 绑定")
    static let acceleration = Self(id: "read.acceleration", title: "硬件加速状态")
    static let wake = Self(id: "action.wake", title: "网络唤醒")
    static let reboot = Self(id: "action.reboot", title: "重启路由器")
    static func read(_ resource: RouterResource) -> Self {
        Self(id: "read." + resource.rawValue, title: resource.title + " · 读取")
    }
    static func device(_ action: String) -> Self {
        Self(id: "device." + action, title: ["set_name": "设备重命名", "set_block_flag": "设备上网权限", "set_flux_limit": "设备限速"][action] ?? "设备操作")
    }
    static func write(_ change: RouterConfigurationChange) -> Self {
        let verb: String, title: String
        switch change.kind {
        case .set: verb = "set"; title = "设置"
        case .add: verb = "add"; title = "新增"
        case .delete: verb = "delete"; title = "删除"
        }
        return Self(id: verb + "." + change.resource.rawValue, title: change.resource.title + " · " + title)
    }
}
