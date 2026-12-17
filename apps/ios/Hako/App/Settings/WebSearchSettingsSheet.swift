import SwiftUI

struct WebSearchSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var original: WebSearchSettings?
    @State private var draft = WebSearchSettings()
    @State private var testing = false
    @State private var error: String?
    @State private var result: TestResult?

    private enum TestResult {
        case success([WebSearchSource])
        case failure(String)
    }

    private var changed: Bool { original != nil && draft.normalized != original }

    var body: some View {
        SettingsSheet(title: "网络搜索", hasChanges: changed, isBusy: testing,
                      saveEnabled: changed && draft.issue == nil && !testing, onSave: save) {
            ScrollViewReader { scroll in
                Form {
                    if let original {
                        servicePicker(saved: original.provider)
                        credentials
                        if draft.provider != .model {
                            connectionTest
                            if let result {
                                testResults(result)
                            }
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
                }
                .disabled(testing)
                .onChange(of: result != nil) { _, visible in
                    if visible { withAnimation { scroll.scrollTo("search-test", anchor: .top) } }
                }
                .onChange(of: draft) { _, _ in result = nil; error = nil }
                .task {
                    guard original == nil else { return }
                    do { draft = try WebSearchSettings.load(); original = draft }
                    catch { self.error = "无法读取搜索配置，请解锁设备后重新打开。" }
                }
            }
        }
    }

    private func servicePicker(saved: WebSearchProvider) -> some View {
        Section {
            Picker("默认搜索服务", selection: $draft.provider) {
                ForEach(WebSearchProvider.allCases, id: \.self) { provider in
                    Text(provider.title).tag(provider)
                }
            }.pickerStyle(.menu).hakoFormRow()
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if saved != draft.provider {
                    Text("当前使用\(saved.title)。点右上角保存后，所有笔记本将切换到\(draft.provider.title)。")
                } else {
                    Text("所有笔记本共用此搜索服务。切换服务不会更换对话模型。")
                }
                if draft.provider == .model {
                    Text("网页搜索使用当前模型的凭据，照片通过维基共享资源查询。")
                } else {
                    Text("网页和图片搜索词会发送给\(draft.provider.title)，图片从来源网站加载。")
                }
                Text("按需搜索，可能额外计费。失败时不会自动切换服务。")
            }
        }
    }

    private var credentials: some View {
        Section {
            HakoFormTextInput(title: "百度千帆 API Key", placeholder: "使用百度千帆时必填",
                              text: $draft.qianfanKey, secure: true)
            HakoFormTextInput(title: "Tavily API Key", placeholder: "使用 Tavily 时必填",
                              text: $draft.tavilyKey, secure: true)
        } header: {
            Text("搜索凭据")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("保存在本机钥匙串。切换服务时保留已填的 Key，清空后保存可移除。")
                if let issue = draft.issue { Text(issue).foregroundStyle(.red) }
            }
        }
    }

    private var connectionTest: some View {
        Section {
            Button(testing ? "正在测试…" : "测试 \(draft.provider.title) 连接") { Task { await test() } }
                .buttonStyle(HakoActionButtonStyle())
                .disabled(testing || draft.issue != nil)
                // Keep the button's corners inside the grouped Form's clipping boundary.
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .id("search-test")
        } footer: {
            Text("使用当前填写的 Key 搜索一次「长城」，会消耗搜索额度。测试不会保存配置。")
                .padding(.horizontal, 16)
        }
        .listSectionMargins(.horizontal, 0)
    }

    private func testResults(_ result: TestResult) -> some View {
        Section {
            switch result {
            case .success(let sources):
                if sources.isEmpty {
                    Label("连接成功，未返回可用网页。", systemImage: "info.circle")
                        .foregroundStyle(.secondary).hakoFormRow()
                } else {
                    Label("连接成功，找到 \(sources.count) 条网页来源", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(HakoStyle.adaptive(0x18743b, 0x5cdb83)).hakoFormRow()
                    ForEach(sources) { source in
                        Link(destination: source.url) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: source.title).lineLimit(2)
                                    Text(verbatim: source.url.host ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).hakoFormRow()
                    }
                }
            case .failure(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Label("连接失败", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                    Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.hakoFormRow()
            }
        } header: {
            Text("\(draft.provider.title) · 测试结果")
        }
        .font(.subheadline)
    }

    private func save() {
        do { try draft.save(); dismiss() }
        catch { self.error = error.localizedDescription }
    }

    private func test() async {
        guard !testing else { return }
        testing = true
        defer { testing = false }
        result = nil
        error = nil
        do {
            let reply = try await WebSearchService.search("长城", settings: draft.normalized)
            result = .success(reply.sources)
        } catch { result = .failure(error.localizedDescription) }
    }
}
