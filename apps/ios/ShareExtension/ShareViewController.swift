import SwiftUI
import UIKit
import ImageIO

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        let text = items.compactMap { $0.attributedContentText?.string }.joined(separator: "\n")
        let host = UIHostingController(rootView: HakoShareComposerView(providers: providers, initialText: text,
            cancel: { [weak self] in self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) },
            finish: { [weak self] in self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil) }))
        addChild(host); host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor), host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        host.didMove(toParent: self)
    }
}

private struct HakoShareComposerView: View {
    let providers: [NSItemProvider]
    let initialText: String
    let cancel: () -> Void
    let finish: () -> Void
    @StateObject private var composer = ShareComposer()
    @State private var deleting: UUID?

    var body: some View {
        SettingsSheet(title: composer.completed ? "已发送" : "分享给 Hako",
            hasChanges: !composer.completed && composer.item == nil && !composer.text.isEmpty,
            isBusy: composer.sending, onClose: { composer.close(); if composer.completed { finish() } else { cancel() } }) {
            Form {
                if composer.completed { completion }
                else {
                    if composer.loading { ProgressView("正在读取截图…").hakoFormRow() }
                    if !composer.images.isEmpty {
                        Section {
                            ScrollView(.horizontal) {
                                HStack(spacing: 12) {
                                    ForEach(composer.images) { image in
                                        VStack(spacing: 6) {
                                            HakoShareThumbnail(data: image.data).frame(width: 66, height: 88).clipShape(RoundedRectangle(cornerRadius: 7))
                                            if composer.item == nil {
                                                Button("移除", role: .destructive) { composer.images.removeAll { $0.id == image.id } }
                                                    .font(.caption).buttonStyle(.borderless).disabled(composer.sending)
                                            }
                                        }
                                    }
                                }.padding(.vertical, 5)
                            }.hakoFormRow()
                        } header: { Text("\(composer.images.count) 张图片") }
                    }
                    Section("发送到") {
                        Picker("目标", selection: $composer.destination) {
                            Text("记账助手").tag(HakoShareDestination.investment)
                            Text("工坊会话").tag(HakoShareDestination.workshop)
                        }.disabled(composer.sending || composer.item != nil).hakoFormRow()
                        if composer.destination == .investment {
                            Text("直接识别截图并保存为新的记账对话。在 Hako 助手历史中可继续核对，入账仍需确认。")
                                .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
                        }
                    }
                    if composer.destination == .workshop { workshop }
                    Section {
                        HakoFormTextInput(title: "补充说明（可选）", placeholder: "想让助手怎么处理这些图片？", text: $composer.text)
                            .disabled(composer.sending || composer.item != nil)
                    }
                    if composer.images.count > composer.destination.maximumImageCount {
                        Text("\(composer.destination.title)每条消息最多添加 \(composer.destination.maximumImageCount) 张图片，请移除多余图片。")
                            .font(.footnote).foregroundStyle(.red).hakoFormRow()
                    }
                    if composer.text.utf16.count > 4_000 {
                        Text("补充说明最多 4,000 个字符，请缩短后发送。")
                            .font(.footnote).foregroundStyle(.red).hakoFormRow()
                    }
                    if let issue = composer.issue { Text(issue).font(.footnote).foregroundStyle(.red).hakoFormRow() }
                    sendControls
                    if composer.item == nil, !composer.pending.isEmpty {
                        Section("未完成的分享") {
                            ForEach(composer.pending) { item in
                                Button { Task { await composer.resume(item) } } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.destination.title + " · \(item.imageIDs.count) 张图片")
                                        Text(item.text.isEmpty ? "截图消息" : item.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }.hakoFormRow().swipeActions {
                                    Button("删除", role: .destructive) { deleting = item.id }
                                }
                            }
                        }
                    }
                    if !composer.unreadableIDs.isEmpty {
                        Section("无法读取的分享") {
                            ForEach(composer.unreadableIDs, id: \.self) { id in
                                Button("删除损坏的分享记录", role: .destructive) { deleting = id }.hakoFormRow()
                            }
                        }
                    }
                    if let item = composer.item, !composer.sending {
                        Button("删除这条未完成的分享", role: .destructive) { deleting = item.id }.hakoFormRow()
                    }
                }
            }
            .background(HakoStyle.background)
            .background { HakoFormKeyboardDismissal().allowsHitTesting(false) }
        }
        .task { await composer.load(providers, initialText: initialText) }
        .task(id: composer.routeID + "|" + composer.destination.rawValue) {
            if !composer.loading, composer.item == nil { await composer.loadCatalog() }
        }
        .onDisappear { composer.close() }
        .alert("删除这条分享？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("保留", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                if let id = deleting { Task { await composer.discard(id) } }
                deleting = nil
            }
        } message: { Text("将移除本机保存的图片和说明。已到达会话的消息不会被撤回。") }
    }

    @ViewBuilder private var workshop: some View {
        Section("选择会话") {
            if composer.routes.isEmpty {
                Text("请先在 Hako 工坊设置中配置执行电脑，并重新打开一次 Hako。")
                    .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
            } else {
                Picker("执行电脑与入口", selection: $composer.routeID) {
                    ForEach(composer.routes) { route in Text(route.name).tag(route.id) }
                }.disabled(composer.sending || composer.item != nil).hakoFormRow()
                if let target = composer.selectedTarget, composer.item != nil {
                    Label(target.applicationName + " / " + target.title, systemImage: "bubble.left").hakoFormRow()
                } else {
                    if composer.loadingCatalog { ProgressView(composer.catalog == nil ? "正在读取会话…" : "正在更新会话…").hakoFormRow() }
                    if let catalog = composer.catalog {
                        Picker("项目", selection: Binding(get: { composer.applicationID }, set: { composer.selectApplication($0) })) {
                            ForEach(catalog.orderedApplications) { app in Text(app.name).tag(app.id) }
                        }.disabled(composer.sending).hakoFormRow()
                        Picker("会话", selection: Binding(get: { composer.conversationChoice }, set: { composer.chooseConversation($0) })) {
                            Text("请选择会话").tag(ShareComposer.ConversationChoice.none)
                            Text("新建会话").tag(ShareComposer.ConversationChoice.new)
                            ForEach(composer.availableSessions) { session in
                                let title = session.title.isEmpty ? "未命名会话" : session.title
                                let state = session.access?.state == "occupied" ? "其他客户端占用" : session.running ? "运行中 · 追加排队消息" : "可发送"
                                Text("\(title) · \(state)").tag(ShareComposer.ConversationChoice.session(session.id))
                                    .disabled(session.access?.state == "occupied")
                            }
                        }.pickerStyle(.menu).disabled(composer.applicationID.isEmpty || composer.sending).hakoFormRow()
                        if catalog.nextCursor != nil {
                            Button("载入更多会话") { Task { await composer.loadCatalog(more: true) } }
                                .disabled(composer.loadingCatalog || composer.sending).hakoFormRow()
                        }
                    }
                    Button("刷新会话") { Task { await composer.loadCatalog() } }
                        .disabled(composer.loadingCatalog || composer.sending).hakoFormRow()
                }
            }
        }
    }

    private var sendControls: some View {
        VStack(spacing: 12) {
            if composer.sending {
                ProgressView(composer.progress)
                Button("停止发送", role: .destructive) { composer.stop() }
                    .buttonStyle(HakoActionButtonStyle(primary: false))
            } else {
                Button(composer.item == nil ? "发送" : "重试原消息") { composer.send() }
                    .buttonStyle(HakoActionButtonStyle()).disabled(!composer.canSend)
            }
            Text("发送过程中请保留此面板。图片将发送至所选电脑或已配置的模型服务商。")
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .hakoFormRow()
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var completion: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                Label("已发送给\(composer.destination.title)", systemImage: "checkmark.circle")
                    .font(.headline)
                Text(composer.reply).font(.subheadline).textSelection(.enabled)
                if composer.destination == .investment {
                    Text("这条分享对话会出现在记账助手的历史会话中。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("完成", action: finish).buttonStyle(HakoActionButtonStyle())
            }.padding(.vertical, 8).hakoFormRow()
        }
    }
}

private struct HakoShareThumbnail: View {
    let data: Data
    var body: some View {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 176] as CFDictionary) {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else { Image(systemName: "photo").foregroundStyle(.secondary) }
    }
}
