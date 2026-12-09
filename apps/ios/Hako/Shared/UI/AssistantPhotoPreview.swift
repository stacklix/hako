import SwiftUI
import Photos
import UIKit

struct AssistantPhotoPreview: View {
    let images: [Data]
    @State private var selection: Int
    @State private var saving = false
    @State private var savedIndices = Set<Int>()
    @State private var showsSaveError = false
    @State private var saveError = ""
    @State private var canOpenSettings = false
    @Environment(\.openURL) private var openURL

    private var saved: Bool { savedIndices.contains(selection) }
    private var canSave: Bool { images.indices.contains(selection) && UIImage(data: images[selection]) != nil }

    init(images: [Data], selection: Int) {
        self.images = images
        _selection = State(initialValue: selection)
    }

    var body: some View {
        SettingsSheet(title: "图片 \(selection + 1)/\(images.count)", isBusy: saving) {
            TabView(selection: $selection) {
                ForEach(images.indices, id: \.self) { index in
                    Group {
                        if let image = UIImage(data: images[index]) {
                            AssistantImageZoom(image: image)
                                .accessibilityLabel("第 \(index + 1) 张图片，可双指缩放")
                        } else {
                            ContentUnavailableView("无法预览图片", systemImage: "photo")
                        }
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .automatic : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .background(HakoStyle.background)
            .safeAreaInset(edge: .bottom) {
                Button { Task { await saveToPhotos() } } label: {
                    HStack(spacing: 8) {
                        if saving { ProgressView() }
                        Label(saving ? "正在保存…" : saved ? "已保存到相册" : "保存到相册",
                              systemImage: saved ? "checkmark" : "square.and.arrow.down")
                    }
                }
                .buttonStyle(HakoActionButtonStyle())
                .disabled(saving || saved || !canSave)
                .padding().background(.bar)
            }
        }
        .alert("无法保存图片", isPresented: $showsSaveError) {
            if canOpenSettings {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button("好", role: .cancel) { }
        } message: { Text(saveError) }
    }

    @MainActor private func saveToPhotos() async {
        guard !saving, !saved, canSave else { return }
        let index = selection
        let data = images[index]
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
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            savedIndices.insert(index)
            UIAccessibility.post(notification: .announcement, argument: "已保存到相册")
        } catch {
            saveError = "保存未完成：\(error.localizedDescription) 请先检查相册再重试。"
            showsSaveError = true
        }
    }
}

private struct AssistantImageZoom: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = AssistantZoomScrollView()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.delegate = context.coordinator
        let picture = context.coordinator.picture
        scroll.picture = picture
        picture.contentMode = .scaleAspectFit
        picture.image = image
        scroll.addSubview(picture)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.picture.image = image
        scroll.setNeedsLayout()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let picture = UIImageView()

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            picture.center = CGPoint(x: max(scrollView.bounds.width, scrollView.contentSize.width) / 2,
                                     y: max(scrollView.bounds.height, scrollView.contentSize.height) / 2)
        }
    }
}

private final class AssistantZoomScrollView: UIScrollView {
    weak var picture: UIImageView?

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1, picture?.frame != bounds {
            picture?.frame = bounds
            contentSize = bounds.size
        }
    }
}
