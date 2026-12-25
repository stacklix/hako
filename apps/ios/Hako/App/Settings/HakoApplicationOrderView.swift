import SwiftUI

enum HakoHomeTab: Hashable {
    case favorites
    case category(HakoApplications.Category)

    static func visibleTabs(in order: HakoApplicationOrder) -> [Self] {
        let categories = HakoApplications.Category.allCases.map(Self.category)
        return Self.favorites.applications(in: order).isEmpty ? categories : [.favorites] + categories
    }

    var title: String {
        switch self {
        case .favorites: "常用"
        case .category(let category): category.title
        }
    }

    var orderKey: String {
        switch self {
        case .favorites: HakoApplicationOrder.favoritesKey
        case .category(let category): category.rawValue
        }
    }

    func applications(in order: HakoApplicationOrder) -> [HakoApplications.Application] {
        let available: [HakoApplications.Application] = switch self {
        case .favorites: HakoApplications.Application.allCases
        case .category(let category): category.applications
        }
        return order.applications(in: orderKey, available: available.map(\.rawValue))
            .compactMap(HakoApplications.Application.init(rawValue:))
    }
}

struct HakoApplicationOrderView: View {
    @AppStorage(HakoApplicationOrder.storageKey) private var orderData = Data()

    var body: some View {
        let order = HakoApplicationOrder(data: orderData)
        List {
            ForEach(HakoHomeTab.visibleTabs(in: order), id: \.self) { tab in
                let apps = tab.applications(in: order)
                if !apps.isEmpty {
                    Section {
                        ForEach(apps) { app in
                            Label { Text(app.title) } icon: { HakoApplicationIcon(application: app, size: 22) }
                                .hakoFormRow()
                                .hakoReorderRow(showsSeparator: app.id != apps.last?.id)
                        }
                        .onMove { offsets, destination in
                            var ids = apps.map(\.rawValue)
                            ids.move(fromOffsets: offsets, toOffset: destination)
                            var updated = HakoApplicationOrder(data: orderData)
                            updated.set(ids, in: tab.orderKey)
                            orderData = updated.data
                        }
                    } header: {
                        Text(tab.title)
                    } footer: {
                        Text("拖动右侧把手调整本分类的子应用顺序，修改自动保存。")
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("子应用排序")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HakoFavoritesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(HakoApplicationOrder.storageKey) private var orderData = Data()
    @State private var draft: [HakoApplications.Application]?

    var body: some View {
        let order = HakoApplicationOrder(data: orderData)
        let initial = HakoHomeTab.favorites.applications(in: order)
        let selection = draft ?? initial
        let changed = selection != initial
        SettingsSheet(title: "常用应用", hasChanges: changed, saveEnabled: changed, onSave: { save(selection) },
                      saveAccessibilityLabel: "保存常用应用") {
            List {
                ForEach(HakoApplications.Category.allCases, id: \.self) { category in
                    Section(category.title) {
                        ForEach(HakoHomeTab.category(category).applications(in: order)) { app in
                            let selected = selection.contains(app)
                            Button {
                                draft = selected ? selection.filter { $0 != app } : selection + [app]
                            } label: {
                                HStack(spacing: 12) {
                                    HakoApplicationIcon(application: app, size: 22)
                                    Text(app.title)
                                    Spacer()
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                        .accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .hakoFormRow()
                        }
                    }
                }
            }
        }
    }

    private func save(_ selection: [HakoApplications.Application]) {
        var order = HakoApplicationOrder(data: orderData)
        order.set(selection.map(\.rawValue), in: HakoApplicationOrder.favoritesKey)
        orderData = order.data
        dismiss()
    }
}
