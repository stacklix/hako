import SwiftUI

enum MihomoStyle {
    static let background = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let line = Color(uiColor: .separator).opacity(0.35)
}

struct MihomoKernelUptimeView: View {
    let state: MihomoJSON
    var active = true
    var labeled = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Group {
            if active && phase == .active && state["status"].text == "running" {
                TimelineView(.periodic(from: .now, by: 1)) { context in content(at: context.date) }
            } else { content(at: .now) }
        }.monospacedDigit()
    }
    @ViewBuilder private func content(at now: Date) -> some View {
        if labeled {
            LabeledContent("已运行", value: MihomoFormat.uptime(state, now: now)
                ?? (["stopped", "errored"].contains(state["status"].text) ? "未运行" : "未提供"))
        } else if let duration = MihomoFormat.uptime(state, now: now) { Text("已运行 " + duration) }
    }
}
extension View {
    func mihomoCard(selected: Bool = false) -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color(uiColor: .tertiarySystemGroupedBackground).mix(with: .blue, by: 0.12) : MihomoStyle.surface, in: RoundedRectangle(cornerRadius: 14))
    }
    func mihomoSeparator() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
struct MihomoField: View {
    let title: String
    @Binding var text: String
    var sensitive = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            if sensitive { HakoConnectionSecretInput(text: $text, label: title) }
            else { TextField("", text: $text).accessibilityLabel(title) }
        }.textInputAutocapitalization(.never).autocorrectionDisabled().mihomoSeparator()
    }
}
struct MihomoNotice: View {
    let text: String
    var error = false
    var body: some View {
        Label(text, systemImage: error ? "exclamationmark.circle" : "info.circle")
            .font(.footnote).foregroundStyle(error ? Color.orange : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}
struct MihomoMenuRow: View {
    let title: String
    var detail = ""
    var symbol = "chevron.right"
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: symbol).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).mihomoSeparator()
    }
}

/// Compact search content for cards; form-row padding is supplied only by the card.
struct MihomoSearchField: View {
    let title: String
    var placeholder = ""
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: $text).font(.subheadline).focused($focused)
                .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(title)
        }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).mihomoCard().contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
            .onChange(of: enabled) { _, value in if !value { focused = false } }
    }
}

struct MihomoMenuField<Selection: Hashable, Options: View>: View {
    let title: String
    let value: String
    @Binding var selection: Selection
    let options: Options
    init(title: String, value: String, selection: Binding<Selection>, @ViewBuilder options: () -> Options) {
        self.title = title; self.value = value; _selection = selection; self.options = options()
    }
    var body: some View {
        Menu {
            Picker(title, selection: $selection) { options }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Text(value).font(.subheadline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title + "：" + value).mihomoSeparator()
    }
}
