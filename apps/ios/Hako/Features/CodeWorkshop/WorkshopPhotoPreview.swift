import SwiftUI
import UIKit
import Photos

struct WorkshopPhotoPreview: View {
    @State private var photos: [WorkshopPhoto]
    let loadMarkup: ((String) throws -> WorkshopPhotoMarkup?)?
    let onAnnotate: ((String, Data, WorkshopPhotoMarkup) throws -> WorkshopPhoto)?
    @State private var selection: String
    private var photo: WorkshopPhoto { photos.first { $0.id == selection } ?? photos[0] }
    private var saved: Bool { savedIDs.contains(photo.id) }

    init(photo: WorkshopPhoto, photos: [WorkshopPhoto] = [],
         loadMarkup: ((String) throws -> WorkshopPhotoMarkup?)? = nil,
         onAnnotate: ((String, Data, WorkshopPhotoMarkup) throws -> WorkshopPhoto)? = nil) {
        _photos = State(initialValue: photos.contains(where: { $0.id == photo.id }) ? photos : [photo])
        _selection = State(initialValue: photo.id)
        self.loadMarkup = loadMarkup; self.onAnnotate = onAnnotate
    }
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var savedIDs = Set<String>()
    @State private var showsSaveError = false
    @State private var saveError = ""
    @State private var canOpenSettings = false
    @State private var editingMarkup: WorkshopPhotoMarkup?
    @State private var history = WorkshopAnnotationHistory()
    @State private var drawing = false
    @State private var rendering = false

    private var saveAnnotation: (() -> Void)? {
        editingMarkup == nil ? nil : { Task { await commitAnnotation() } }
    }

    var body: some View {
        SettingsSheet(title: editingMarkup != nil ? "标注图片" : photos.count > 1 ? "图片 \((photos.firstIndex { $0.id == selection } ?? 0) + 1)/\(photos.count)" : "图片",
                      hasChanges: editingMarkup.map { $0.annotation != history.annotation } ?? false,
                      isBusy: saving || rendering || drawing,
                      saveEnabled: editingMarkup?.annotation != history.annotation,
                      onSave: saveAnnotation, saveInProgress: rendering, saveAccessibilityLabel: "保存图片标注",
                      onClose: { if editingMarkup != nil { editingMarkup = nil } else { dismiss() } }) {
          Group {
            if let editingMarkup {
                WorkshopPhotoAnnotationEditor(original: editingMarkup.original, history: $history, drawing: $drawing)
            } else {
            TabView(selection: $selection) {
                ForEach(photos) { item in
                    Group {
                        if let image = UIImage(data: item.data) {
                            WorkshopImageZoom(image: image)
                                .accessibilityLabel("图片，可左右滑动切换、双指缩放")
                        } else {
                            ContentUnavailableView("无法预览图片", systemImage: "photo")
                        }
                    }.tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task { await saveToPhotos() }
                } label: {
                    HStack(spacing: 8) {
                        if saving { ProgressView() }
                        Label(saving ? "正在保存…" : saved ? "已保存到相册" : "保存到相册",
                              systemImage: saved ? "checkmark" : "square.and.arrow.down")
                    }
                }
                .buttonStyle(HakoActionButtonStyle())
                .disabled(saving || saved)
                .padding()
                .background(.bar)
            }
            }
          }
          .toolbar {
              if onAnnotate != nil, editingMarkup == nil {
                  ToolbarItem(placement: .topBarTrailing) {
                      Button(action: beginAnnotation) { Image(systemName: "pencil.tip") }
                          .disabled(saving || rendering).accessibilityLabel("标注当前图片")
                  }
              }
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

    @MainActor private func beginAnnotation() {
        do {
            let markup = try loadMarkup?(photo.id) ?? WorkshopPhotoMarkup(original: photo.data, annotation: .init())
            history = WorkshopAnnotationHistory(markup.annotation); editingMarkup = markup
        } catch { saveError = error.localizedDescription; canOpenSettings = false; showsSaveError = true }
    }

    @MainActor private func commitAnnotation() async {
        guard !rendering, !drawing, let original = editingMarkup?.original, let onAnnotate else { return }
        let id = photo.id, markup = WorkshopPhotoMarkup(original: original, annotation: history.annotation)
        rendering = true
        defer { rendering = false }
        do {
            let data = try await Task.detached(priority: .userInitiated) { try WorkshopPhotoAnnotationRenderer.render(markup) }.value
            guard let index = photos.firstIndex(where: { $0.id == id }) else { return }
            let replacement = try onAnnotate(id, data, markup)
            photos[index] = replacement; selection = replacement.id; editingMarkup = nil
            UIAccessibility.post(notification: .announcement, argument: "标注已保存到待发送图片")
        } catch { saveError = error.localizedDescription; canOpenSettings = false; showsSaveError = true }
    }

    @MainActor private func saveToPhotos() async {
        guard !saving, !saved else { return }
        let selectedPhoto = photo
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
            let data = selectedPhoto.data
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            savedIDs.insert(selectedPhoto.id)
            UIAccessibility.post(notification: .announcement, argument: "已保存到相册")
        } catch {
            saveError = "保存未完成：\(error.localizedDescription) 请先检查相册再重试。"
            showsSaveError = true
        }
    }
}

struct WorkshopImageZoom: UIViewRepresentable {
    let image: UIImage
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = WorkshopZoomScrollView()
        scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 5
        scroll.delegate = context.coordinator
        let picture = context.coordinator.picture
        scroll.picture = picture
        picture.contentMode = .scaleAspectFit; picture.image = image
        scroll.addSubview(picture)
        return scroll
    }
    func updateUIView(_ scroll: UIScrollView, context: Context) {
        let picture = context.coordinator.picture
        picture.image = image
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

private final class WorkshopZoomScrollView: UIScrollView {
    weak var picture: UIImageView?
    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1, picture?.frame != bounds {
            picture?.frame = bounds
            contentSize = bounds.size
        }
    }
}
