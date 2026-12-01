import SwiftUI

struct HakoConnectionTestFeedback: Equatable {
    let id = UUID()
    let succeeded: Bool
    let expiresAt = Date().addingTimeInterval(3)
}

/// Short-lived button feedback; the detailed result below the button stays visible.
struct HakoConnectionTestLabel: View {
    let local: Bool
    let testing: Bool
    let feedback: HakoConnectionTestFeedback?
    @State private var expiredID: UUID?

    private var visibleFeedback: HakoConnectionTestFeedback? {
        guard !testing, let feedback, feedback.id != expiredID, feedback.expiresAt > Date() else { return nil }
        return feedback
    }
    private var title: String {
        if testing { return "正在测试…" }
        if let feedback = visibleFeedback { return feedback.succeeded ? "测试成功" : "测试失败" }
        return local ? "测试内网连接" : "测试公网连接"
    }

    var body: some View {
        HStack(spacing: 8) {
            if testing {
                ProgressView().controlSize(.small)
            } else if let feedback = visibleFeedback {
                Image(systemName: feedback.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(feedback.succeeded ? Color.green : Color.red)
                    .accessibilityHidden(true)
            }
            Text(title)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel((local ? "内网连接，" : "公网连接，") + title)
        .task(id: feedback?.id) {
            guard let feedback else { return }
            let remaining = feedback.expiresAt.timeIntervalSinceNow
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            expiredID = feedback.id
        }
    }
}

/// Public authentication and route-local headers, edited without mutating a row draft until confirmed.
struct HakoConnectionHTTPFields: View {
    @Binding var headers: [HakoConnectionHeader]
    let scope: String
    var showsAuthentication = false
    let edit: (HakoConnectionHeader) -> Void

    private var customHeaders: [HakoConnectionHeader] {
        headers.filter { !showsAuthentication || !HakoConnectionHeader.authenticationNames.contains($0.normalizedName) }
    }

    var body: some View {
        Group {
            if showsAuthentication {
                field("X-App-Id") {
                    TextField("输入应用 ID（可选）", text: authentication("X-App-Id"))
                        .textContentType(nil).accessibilityLabel(scope + " X-App-Id")
                }
                field("X-App-Token") {
                    HakoConnectionSecretInput(text: authentication("X-App-Token"), label: scope + " X-App-Token")
                }
            }
            HStack {
                Text("自定义请求头")
                Spacer()
                Text(customHeaders.isEmpty ? "未配置" : "\(customHeaders.count) 项")
            }
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            ForEach(customHeaders) { header in
                Button { edit(header) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(header.name).font(.subheadline).foregroundStyle(.primary)
                            Text(header.value.isEmpty ? "值为空" : "值已隐藏").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("编辑" + scope + "请求头 " + header.name)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
            Button { edit(HakoConnectionHeader()) } label: {
                Label("添加请求头", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.plain).accessibilityLabel("添加" + scope + "请求头")
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func authentication(_ name: String) -> Binding<String> {
        Binding(get: { HakoConnectionHeader.authenticationValue(name, in: headers) },
                set: { headers = HakoConnectionHeader.settingAuthentication(name, value: $0, in: headers) })
    }
    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}

struct HakoConnectionSecretInput: View {
    @Binding var text: String
    let label: String
    var wholeRowFocus = false
    var copySource: String? = nil
    @State private var revealed = false
    @State private var focused = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if wholeRowFocus {
                VStack(alignment: .leading, spacing: 6) {
                    Text(label).font(.subheadline).foregroundStyle(.secondary)
                    editor.padding(.trailing, copySource == nil ? 44 : 92)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .contentShape(Rectangle())
                // Keep native cursor placement; only extend focus to the row's empty space.
                .simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
                .overlay(alignment: .bottomTrailing) {
                    actions.padding(.trailing, 20).padding(.bottom, 12)
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    editor
                    actions
                }
            }
        }
        .onChange(of: phase) { _, value in if value != .active { revealed = false } }
        .onDisappear { revealed = false; focused = false }
    }

    private var actions: some View {
        HStack(spacing: 4) {
            revealButton
            if let copySource {
                HakoClipboardCopyButton(text: text, source: copySource, sensitive: true)
            }
        }
    }

    private var editor: some View {
        HakoSecureTextEditor(text: $text, isSecure: !revealed, label: label, usesSecureInputTraits: false,
                             isFocused: wholeRowFocus ? $focused : nil)
            .frame(minHeight: 44).privacySensitive()
    }

    private var revealButton: some View {
        Button { revealed.toggle() } label: {
            Image(systemName: revealed ? "eye.slash" : "eye")
                .foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((revealed ? "隐藏 " : "显示 ") + label)
        .accessibilityValue(revealed ? "已显示" : "已隐藏")
    }
}

struct HakoConnectionHeaderEditor: View {
    let initial: HakoConnectionHeader
    let scope: String
    @Binding var headers: [HakoConnectionHeader]
    let reservedNames: Set<String>
    @State private var draft: HakoConnectionHeader
    @State private var error: String?
    @State private var deleting = false
    @FocusState private var nameFocused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dismiss) private var dismiss

    init(initial: HakoConnectionHeader, scope: String, headers: Binding<[HakoConnectionHeader]>, reservedNames: Set<String>) {
        self.initial = initial; self.scope = scope; _headers = headers; self.reservedNames = reservedNames
        _draft = State(initialValue: initial)
    }
    private var existing: Bool { headers.contains { $0.id == initial.id } }
    var body: some View {
        SettingsSheet(title: existing ? "编辑请求头" : "添加请求头", hasChanges: draft != initial,
                      saveEnabled: !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      onSave: save, saveAccessibilityLabel: "完成请求头编辑") {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Header 名称").font(.subheadline).foregroundStyle(.secondary)
                        TextField("例如 X-Service", text: $draft.name).accessibilityLabel("Header 名称")
                            .focused($nameFocused)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { if enabled { nameFocused = true } })
                    .listRowInsets(EdgeInsets())
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 20 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width - 20 }
                    HakoConnectionSecretInput(text: $draft.value, label: "Header 值", wholeRowFocus: true)
                        .listRowInsets(EdgeInsets())
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 20 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width - 20 }
                } header: { Text(scope + "自定义请求头") } footer: {
                    Text("添加后即启用。完成编辑后，仍需保存连接设置才会生效。")
                }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
                if existing {
                    Button("删除此请求头", role: .destructive) { deleting = true }
                        .buttonStyle(HakoActionButtonStyle(destructive: true))
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        .hakoDeleteConfirmation(Text("删除此请求头？"), isPresented: $deleting,
                                message: Text("将移除" + scope + "的 " + initial.name + "，保存连接设置后生效。")) {
            headers.removeAll { $0.id == initial.id }
            dismiss()
        }
    }
    private func save() {
        do {
            let value = try draft.validated(among: headers, reservedNames: reservedNames)
            if let index = headers.firstIndex(where: { $0.id == initial.id }) { headers[index] = value }
            else { headers.append(value) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
