import SwiftUI
import UIKit

enum WorkshopPhotoAnnotationError: LocalizedError {
    case invalidImage, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalidImage: "无法读取图片或标注数据。"
        case .tooLarge: "标注图片超过大小限制，请减少标注后重试。"
        }
    }
}

enum WorkshopPhotoAnnotationRenderer {
    static func render(_ markup: WorkshopPhotoMarkup) throws -> Data {
        guard markup.annotation.isValid, let image = UIImage(data: markup.original),
              image.size.width > 0, image.size.height > 0 else { throw WorkshopPhotoAnnotationError.invalidImage }
        if markup.annotation.strokes.isEmpty { return markup.original }
        let ratio = min(1, 2048 / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, (image.size.width * ratio).rounded()), height: max(1, (image.size.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { output in
            UIColor.white.setFill(); output.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
            let context = output.cgContext
            context.setLineCap(.round); context.setLineJoin(.round)
            for stroke in markup.annotation.strokes {
                let rgb = stroke.ink.rgb
                context.setStrokeColor(UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                                               blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor)
                let width = CGFloat(stroke.width) * size.width
                context.setLineWidth(width)
                let points = stroke.points.map { CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height) }
                if points.count == 1, let point = points.first {
                    context.setFillColor(UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                                                 blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor)
                    context.fillEllipse(in: CGRect(x: point.x - width / 2, y: point.y - width / 2, width: width, height: width))
                } else { context.addLines(between: points); context.strokePath() }
            }
        }
        for quality in [0.9, 0.75, 0.6, 0.4] {
            if let data = rendered.jpegData(compressionQuality: quality), data.count <= 2_000_000 { return data }
        }
        throw WorkshopPhotoAnnotationError.tooLarge
    }
}

struct WorkshopPhotoAnnotationEditor: View {
    let original: Data
    @Binding var history: WorkshopAnnotationHistory
    @Binding var drawing: Bool
    @State private var ink: WorkshopImageAnnotation.Ink = .red
    @State private var width = 6.0
    @State private var active: WorkshopImageAnnotation.Stroke?
    @GestureState private var dragging = false
    @State private var image: UIImage?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if let image {
                GeometryReader { proxy in
                    let ratio = min(proxy.size.width / image.size.width, proxy.size.height / image.size.height)
                    let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
                    ZStack {
                        Image(uiImage: image).resizable()
                        Canvas { context, bounds in
                            for stroke in history.annotation.strokes + (active.map { [$0] } ?? []) {
                                guard let first = stroke.points.first else { continue }
                                let penWidth = CGFloat(stroke.width) * bounds.width
                                let point = CGPoint(x: first.x * bounds.width, y: first.y * bounds.height)
                                if stroke.points.count == 1 {
                                    context.fill(Path(ellipseIn: CGRect(x: point.x - penWidth / 2, y: point.y - penWidth / 2,
                                                                        width: penWidth, height: penWidth)), with: .color(color(stroke.ink)))
                                } else {
                                    var path = Path(); path.move(to: point)
                                    for p in stroke.points.dropFirst() { path.addLine(to: CGPoint(x: p.x * bounds.width, y: p.y * bounds.height)) }
                                    context.stroke(path, with: .color(color(stroke.ink)), style: StrokeStyle(lineWidth: penWidth, lineCap: .round, lineJoin: .round))
                                }
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).updating($dragging) { _, value, _ in value = true }.onChanged { value in
                            guard size.width > 0, size.height > 0 else { return }
                            let point = WorkshopImageAnnotation.Point(x: value.location.x / size.width, y: value.location.y / size.height)
                            if active == nil { active = .init(points: [], ink: ink, width: min(0.1, width / size.width)); drawing = true }
                            if (active?.points.count ?? 0) < 100_000 { active?.points.append(point) }
                        }.onEnded { _ in
                            if let active, !history.append(active) { error = "标注内容过多，请撤销部分笔画后重试。" }
                            active = nil; drawing = false
                        })
                        .accessibilityLabel("图片标注区域，拖动画线圈出位置")
                    }
                    .frame(width: size.width, height: size.height)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }.padding(.horizontal, 16)
            } else { ProgressView("正在读取图片…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            if let error { Text(error).font(.caption).foregroundStyle(.red).padding(8) }
            tools
        }
        .background(HakoStyle.background)
        .task {
            let data = original
            let decoded = await Task.detached(priority: .userInitiated) { UIImage(data: data) }.value
            guard !Task.isCancelled else { return }
            image = decoded
            if decoded == nil { error = "无法读取图片。" }
        }
        .onDisappear { active = nil; drawing = false }
        .onChange(of: dragging) { if !dragging { active = nil; drawing = false } }
    }

    private var tools: some View {
        VStack(spacing: 8) {
            HStack {
                Label("标记笔", systemImage: "pencil.tip").font(.subheadline.weight(.medium))
                Spacer()
                Button { history.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44) }
                    .disabled(!history.canUndo).accessibilityLabel("撤销上一笔")
                Button { history.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44) }
                    .disabled(!history.canRedo).accessibilityLabel("重做上一笔")
            }
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    ForEach(WorkshopImageAnnotation.Ink.allCases, id: \.self) { value in
                        Button { ink = value } label: {
                            Circle().fill(color(value)).frame(width: 22, height: 22)
                                .padding(5).overlay { Circle().strokeBorder(ink == value ? HakoStyle.text : .clear, lineWidth: 2) }
                                .frame(width: 36, height: 44)
                        }.buttonStyle(.plain).accessibilityLabel(value.title)
                            .accessibilityAddTraits(ink == value ? .isSelected : [])
                    }
                }
                Text("粗细").font(.caption).fixedSize()
                Slider(value: $width, in: 3...14).tint(HakoStyle.text).accessibilityLabel("画笔粗细")
            }
        }
        .disabled(drawing)
        .buttonStyle(.plain).padding(.horizontal, 16).padding(.bottom, 12)
        .background(.bar)
    }

    private func color(_ ink: WorkshopImageAnnotation.Ink) -> Color {
        Color(red: Double((ink.rgb >> 16) & 255) / 255, green: Double((ink.rgb >> 8) & 255) / 255, blue: Double(ink.rgb & 255) / 255)
    }
}
