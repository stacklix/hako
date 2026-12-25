import SwiftUI

struct HandyToolsRSAView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var deriving = false
    @State private var bits = 2048
    @State private var format = RSAKeyFormat.pem
    @State private var pair: RSAKeyResult?
    @State private var derived: RSAKeyResult?
    @State private var input = ""
    @State private var inputVisible = false
    @State private var focused = false
    @State private var problem: String?
    @State private var operation: Task<Void, Never>?

    private var busy: Bool { operation != nil }
    private var action: String {
        if busy { return "正在生成…" }
        if deriving { return "生成公钥" }
        return pair == nil ? "生成密钥对" : "重新生成密钥对"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Picker("操作", selection: $deriving) {
                    Text("生成密钥对").tag(false)
                    Text("私钥生成公钥").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(busy)
                .onChange(of: deriving) { _, _ in
                    focused = false
                    inputVisible = false
                    problem = nil
                }

                if deriving { inputSection }
                settings
                generateButton

                if let result = deriving ? derived : pair {
                    results(result)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .onAppear { if pair == nil && !busy { run() } }
        .onChange(of: phase) { _, newPhase in
            if newPhase != .active { inputVisible = false }
        }
        .onDisappear {
            operation?.cancel()
            operation = nil
            input = ""
            focused = false
            inputVisible = false
            derived = nil
            pair = nil
            problem = nil
            deriving = false
        }
    }

    private var inputSection: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("私钥").font(.subheadline).foregroundStyle(.secondary)
                HakoSecureTextEditor(text: $input, isSecure: !inputVisible, label: "私钥",
                                     isFocused: $focused, maximumHeight: 132)
                    .frame(minHeight: 98, alignment: .topLeading)
                    .privacySensitive()
                    .overlay(alignment: .topLeading) {
                        if input.isEmpty {
                            Text("粘贴 PEM 或单行 Base64 私钥")
                                .font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if !busy { focused = true } })
            .onChange(of: input) { _, value in
                derived = nil
                problem = nil
                if value.isEmpty { inputVisible = false }
            }

            Divider().padding(.horizontal, 16)
            HStack(spacing: 14) {
                if let key = pair?.privateKey {
                    Button("使用刚生成的私钥") {
                        focused = false
                        inputVisible = false
                        input = RSAKeyEncoding.text(key, privateKey: true, format: format)
                    }
                }
                Spacer(minLength: 0)
                Button(inputVisible ? "隐藏" : "显示") { inputVisible.toggle() }
                    .disabled(input.isEmpty)
                Button("清空") { input = "" }.disabled(input.isEmpty)
            }
            .font(.subheadline).buttonStyle(.borderless).tint(HakoStyle.link)
            .padding(.horizontal, 16).frame(minHeight: 44)
        }
        .disabled(busy)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
    }

    private var settings: some View {
        VStack(spacing: 0) {
            if !deriving {
                setting("密钥长度") {
                    Picker("密钥长度", selection: $bits) {
                        ForEach(RSAKeyGenerator.lengths, id: \.self) { length in
                            Text(String(length)).tag(length).accessibilityLabel("\(String(length)) 位")
                        }
                    }
                    .disabled(busy)
                }
                Divider()
            }
            setting(deriving ? "公钥格式" : "密钥格式") {
                Picker(deriving ? "公钥格式" : "密钥格式", selection: $format) {
                    ForEach(RSAKeyFormat.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
    }

    private func setting<Content: View>(_ name: String, @ViewBuilder picker: () -> Content) -> some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            Text(name).fixedSize(horizontal: true, vertical: false)
            picker().pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
        }
        .padding(.vertical, 12)
    }

    private var generateButton: some View {
        VStack(spacing: 10) {
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.red).hakoFormRow()
            }
            Button(action: run) {
                Label(action, systemImage: "key")
            }
            .buttonStyle(HakoActionButtonStyle())
            .disabled(busy || (deriving && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            Label("仅在本机处理，离开工具后清除密钥", systemImage: "checkmark.shield")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func results(_ result: RSAKeyResult) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("生成结果 · \(String(result.bits)) 位").foregroundStyle(.secondary)
                Spacer()
                Button("清除结果") {
                    if deriving { derived = nil } else { pair = nil }
                    problem = nil
                }
                .tint(HakoStyle.link).disabled(busy)
            }
            .font(.subheadline).padding(.horizontal, 6)
            RSAOutputView(data: result.publicKey, isPrivate: false, format: format)
            if let key = result.privateKey {
                RSAOutputView(data: key, isPrivate: true, format: format)
            }
        }
    }

    private func run() {
        guard !busy else { return }
        focused = false
        inputVisible = false
        problem = nil
        let source = deriving ? input : nil
        let length = bits
        operation = Task {
            defer { if !Task.isCancelled { operation = nil } }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    if let source { return try RSAKeyGenerator.derive(from: source) }
                    return try RSAKeyGenerator.generate(bits: length)
                }.value
                guard !Task.isCancelled else { return }
                if source == nil { pair = result } else { derived = result }
            } catch {
                guard !Task.isCancelled else { return }
                if source != nil { derived = nil }
                problem = error.localizedDescription
            }
        }
    }
}

private struct RSAOutputView: View {
    let data: Data
    let isPrivate: Bool
    let format: RSAKeyFormat
    @Environment(\.scenePhase) private var phase
    @State private var expanded = false

    var body: some View {
        let text = RSAKeyEncoding.text(data, privateKey: isPrivate, format: format)
        let title = isPrivate ? "私钥" : "公钥"
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title).font(.body.weight(.semibold))
                Text(isPrivate ? "PKCS#8" : "SPKI").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { expanded.toggle() } label: {
                    if isPrivate {
                        Label(expanded ? "隐藏" : "显示", systemImage: expanded ? "eye.slash" : "eye")
                    } else {
                        Text(expanded ? "收起" : "展开")
                    }
                }
                .font(.subheadline).buttonStyle(.plain).frame(minHeight: 44)
                HakoClipboardCopyButton(text: text, source: title, sensitive: isPrivate, showsTitle: true)
                    .font(.subheadline)
            }
            Group {
                if isPrivate && !expanded {
                    Label("••••  ••••  ••••  ••••", systemImage: "lock")
                        .foregroundStyle(.secondary).accessibilityLabel("私钥已隐藏")
                } else {
                    Text(verbatim: text).font(.footnote.monospaced())
                        .lineLimit(expanded ? nil : 4)
                        .textSelection(.enabled).privacySensitive(isPrivate)
                }
            }
            .hakoFormRow().padding(12)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.horizontal, 15).padding(.top, 4).padding(.bottom, 15)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
        .onChange(of: data) { _, _ in expanded = false }
        .onChange(of: phase) { _, value in
            if isPrivate && value != .active { expanded = false }
        }
    }
}
