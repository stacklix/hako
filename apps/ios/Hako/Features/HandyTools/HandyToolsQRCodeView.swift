import Photos
import SwiftUI
import UIKit

struct HandyToolsQRCodeView: View {
    @Environment(\.openURL) private var openURL
    @FocusState private var editing: Bool
    @State private var text = ""
    @State private var result: QRCodeImage?
    @State private var generating = false
    @State private var saving = false
    @State private var saved = false
    @State private var generationError: String?
    @State private var generationTask: Task<Void, Never>?
    @State private var showsSaveError = false
    @State private var saveError = ""
    @State private var canOpenSettings = false

    private var isBusy: Bool { generating || saving }
    private var tooLong: Bool { text.utf8.count > QRCodePayload.maximumByteCount }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("二维码内容").font(.subheadline).foregroundStyle(.secondary)
                    TextEditor(text: $text)
                        .frame(minHeight: 150)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editing)
                        .accessibilityLabel("二维码内容")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if !isBusy { editing = true } }
                .disabled(isBusy)
                .hakoFormRow()
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(text.utf8.count) / \(QRCodePayload.maximumByteCount) 字节 · UTF-8")
                    Text("支持文本、网址、中文和换行，按输入原文生成。")
                    if tooLong {
                        Text(QRCodeGenerationError.tooLong.localizedDescription).foregroundStyle(.red)
                    }
                    if let generationError { Text(generationError).foregroundStyle(.red) }
                }
            }

            VStack {
                Button(action: generate) {
                    Label(generating ? "正在生成…" : "生成二维码", systemImage: "qrcode")
                }
                .buttonStyle(HakoActionButtonStyle())
                .disabled(text.isEmpty || tooLong || isBusy)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if let result {
                Section {
                    Image(uiImage: UIImage(cgImage: result.image))
                        .interpolation(.none).resizable().scaledToFit()
                        .frame(maxWidth: 280)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .accessibilityLabel("生成的二维码图片")
                        .hakoFormRow()
                    Button { Task { await saveToPhotos(result) } } label: {
                        Label(saving ? "正在保存…" : saved ? "已保存到相册" : "保存到相册",
                              systemImage: saved ? "checkmark" : "square.and.arrow.down")
                    }
                    .buttonStyle(HakoActionButtonStyle())
                    .disabled(isBusy || saved)
                    .hakoFormRow()
                } header: {
                    Text("二维码预览")
                } footer: {
                    Text("PNG · \(result.pixelSize) × \(result.pixelSize) 像素。图片与预览内容一致，已保留扫码所需白边。")
                }
            }
            Text("内容与图片仅在本机处理，不上传或保存生成历史。")
                .font(.footnote).foregroundStyle(.secondary)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { editing = false }
            }
        }
        .onChange(of: text) { _, _ in result = nil; saved = false; generationError = nil }
        .onDisappear { generationTask?.cancel() }
        .alert("无法保存二维码", isPresented: $showsSaveError) {
            if canOpenSettings {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button("好", role: .cancel) { }
        } message: { Text(saveError) }
    }

    private func generate() {
        guard !isBusy else { return }
        editing = false
        generationError = nil
        saved = false
        let content = text
        generating = true
        generationTask = Task { @MainActor in
            defer { generating = false }
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    try QRCodeGenerator.generate(QRCodePayload(content))
                }.value
                guard !Task.isCancelled else { return }
                result = image
            } catch {
                guard !Task.isCancelled else { return }
                generationError = error.localizedDescription
            }
        }
    }

    @MainActor private func saveToPhotos(_ image: QRCodeImage) async {
        guard !isBusy, !saved else { return }
        saving = true
        canOpenSettings = false
        defer { saving = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized else {
            canOpenSettings = status == .denied
            saveError = canOpenSettings
                ? "请在系统设置中允许 Hako 添加照片，然后重新保存。"
                : "系统未允许添加照片，请检查设备的相册权限或访问限制。"
            showsSaveError = true
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: image.png, options: nil)
            }
            saved = true
            UIAccessibility.post(notification: .announcement, argument: "二维码已保存到相册")
        } catch {
            saveError = "保存未完成：\(error.localizedDescription) 请先检查相册再重试。"
            showsSaveError = true
        }
    }
}
