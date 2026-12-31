import SwiftUI
import UIKit
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

// Offsets are fractions of the crop square, independent of display scale.
struct PortraitCrop: Equatable {
    var zoom: CGFloat = 1
    var offset = CGSize.zero

    func adjusted(for image: CGSize, scale: CGFloat = 1, drag: CGSize = .zero) -> Self {
        let z = min(8, max(1, zoom * scale))
        let factor = z / min(image.width, image.height)
        func clamp(_ length: CGFloat, _ shift: CGFloat) -> CGFloat {
            let limit = max(0, (length * factor - 1) / 2)
            return min(limit, max(-limit, shift))
        }
        return Self(zoom: z, offset: CGSize(
            width: clamp(image.width, offset.width * z / zoom + drag.width),
            height: clamp(image.height, offset.height * z / zoom + drag.height)
        ))
    }

    func frame(for image: CGSize, side: CGFloat) -> CGRect {
        let factor = side * zoom / min(image.width, image.height)
        let width = image.width * factor
        let height = image.height * factor
        return CGRect(x: (side - width) / 2 + side * offset.width,
                      y: (side - height) / 2 + side * offset.height,
                      width: width, height: height)
    }

    @MainActor func png(_ image: UIImage) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format)
        return renderer.image { _ in image.draw(in: frame(for: image.size, side: 512)) }.pngData()
    }
}

enum PortraitInput {
    private static let maxBytes = 40 * 1024 * 1024

    static func fromFile(_ url: URL) throws -> UIImage {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let bytes = info.fileSize, bytes <= maxBytes else {
            throw Failure("40MB以内の画像を選んでください。")
        }
        return try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func decode(_ data: Data) throws -> UIImage {
        guard data.count <= maxBytes else { throw Failure("40MB以内の画像を選んでください。") }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure("画像を読み込めませんでした。別の画像を選んでください。")
        }
        return UIImage(cgImage: bitmap)
    }
}

struct PortraitImport: View {
    let apply: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var image: UIImage?
    @State private var crop = PortraitCrop()
    @GestureState private var gesture: PortraitCrop?
    @State private var loading: Task<Void, Never>?
    @State private var error = ""

    init(image: UIImage? = nil, apply: @escaping (Data) -> Void) {
        _image = State(initialValue: image)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let image {
                    cropArea(image)
                    controls(image)
                } else {
                    Spacer()
                    Image(systemName: "person.crop.circle").font(.system(size: 76)).foregroundStyle(Color.pine)
                    Text("顔が写った画像を選択").font(.headline)
                    Text("端末には切り抜いた部分だけを保存します。画像をAIに送ることはありません。")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Spacer()
                }
                if !error.isEmpty {
                    Text(error).font(.footnote).foregroundStyle(Color.warningText)
                }
                if loading != nil {
                    ProgressView("読み込み中").frame(minHeight: 44)
                } else {
                    HStack(spacing: 12) {
                        PhotosPicker(selection: $item, matching: .images) {
                            Label("写真", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity, minHeight: 32)
                        }
                        Button { pickingFile = true } label: {
                            Label("ファイル", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 32)
                        }
                    }.buttonStyle(.bordered)
                }
            }
            .padding(20)
            .background(Color.paper)
            .navigationTitle("画像から作成").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("決定") {
                        guard let image, let data = crop.png(image) else {
                            error = "切り抜きに失敗しました。"
                            return
                        }
                        apply(data)
                        dismiss()
                    }.disabled(image == nil || loading != nil)
                }
            }
            .onChange(of: item) { _, selected in
                guard let selected else { return }
                item = nil
                load {
                    guard let data = try await selected.loadTransferable(type: Data.self) else {
                        throw Failure("写真を読み込めませんでした。")
                    }
                    return try await Task.detached { try PortraitInput.decode(data) }.value
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
                switch result {
                case .success(let url):
                    load { try await Task.detached { try PortraitInput.fromFile(url) }.value }
                case .failure(let failure):
                    if (failure as NSError).code != NSUserCancelledError { error = "ファイルを開けませんでした。" }
                }
            }
        }
        .onDisappear { loading?.cancel() }
        .readingAppearance()
    }

    private func load(_ action: @escaping () async throws -> UIImage) {
        error = ""
        loading = Task {
            defer { loading = nil }
            do {
                let result = try await action()
                try Task.checkCancellation()
                image = result
                crop = PortraitCrop()
            } catch is CancellationError {
            } catch {
                self.error = (error as? Failure)?.localizedDescription ?? "画像を開けませんでした。別の画像を選んでください。"
            }
        }
    }

    private func preview(_ image: UIImage, side: CGFloat) -> some View {
        let rect = (gesture ?? crop).frame(for: image.size, side: side)
        return Image(uiImage: image).resizable()
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .frame(width: side, height: side)
            .background(Color.reply).clipped()
    }

    private func cropArea(_ image: UIImage) -> some View {
        GeometryReader { box in
            let side = max(1, min(box.size.width, box.size.height))
            preview(image, side: side)
                .overlay {
                    ZStack {
                        Rectangle().fill(.black.opacity(0.52))
                        Circle().blendMode(.destinationOut)
                    }.compositingGroup()
                }
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .contentShape(Rectangle())
                .gesture(adjust(image, side: side))
                .position(x: box.size.width / 2, y: box.size.height / 2)
        }
    }

    private func adjust(_ image: UIImage, side: CGFloat) -> some Gesture {
        let both = DragGesture(minimumDistance: 1).simultaneously(with: MagnifyGesture())
        func value(_ input: SimultaneousGesture<DragGesture, MagnifyGesture>.Value) -> PortraitCrop {
            let move = input.first?.translation ?? .zero
            return crop.adjusted(for: image.size, scale: input.second?.magnification ?? 1,
                                 drag: CGSize(width: move.width / side, height: move.height / side))
        }
        return both.updating($gesture) { input, state, _ in state = value(input) }
            .onEnded { crop = value($0) }
    }

    private func controls(_ image: UIImage) -> some View {
        VStack(spacing: 10) {
            HStack {
                preview(image, side: 40).clipShape(Circle())
                Text("本編サイズ").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("中央に戻す") { crop = PortraitCrop() }.font(.callout)
            }
            Slider(value: Binding(get: { crop.zoom }, set: {
                crop = crop.adjusted(for: image.size, scale: $0 / crop.zoom)
            }), in: 1...8).accessibilityLabel("拡大率")
            Text("ドラッグで移動、ピンチで拡大・縮小")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
