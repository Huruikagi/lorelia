import SwiftUI
import UIKit

extension WikiPage {
    var portraitParts: [UInt32] {
        avatar.isEmpty ? defaultAvatar(id: id) : avatar
    }
}

struct PortraitSource: EnvironmentKey {
    let local: LocalStory?
    let drafts: [String: Data]
    static let defaultValue = PortraitSource(local: nil, drafts: [:])
}

extension EnvironmentValues {
    var portraitSource: PortraitSource {
        get { self[PortraitSource.self] }
        set { self[PortraitSource.self] = newValue }
    }
}

// Serialize rasterization away from the scrolling and typing paths.
private actor PortraitCache {
    static let shared = PortraitCache()
    private let images = NSCache<NSString, UIImage>()

    init() { images.totalCostLimit = 12 * 1024 * 1024 }

    func photo(id: String, source: PortraitSource, preview: Data?) async -> UIImage? {
        let key = "\(source.local?.accountKey ?? ""):\(id)" as NSString
        if let hit = images.object(forKey: key) { return hit }
        var bytes = preview ?? source.drafts[id]
        if bytes == nil { bytes = try? await source.local?.photo(id) }
        guard !Task.isCancelled, let bytes, let image = UIImage(data: bytes) else { return nil }
        images.setObject(image, forKey: key, cost: 512 * 512 * 4)
        return image
    }

    func image(parts: [UInt32], pixels: UInt32) -> UIImage? {
        let key = "\(pixels):\(parts)" as NSString
        if let hit = images.object(forKey: key) { return hit }
        guard !Task.isCancelled, let data = avatarPng(parts: parts, size: pixels),
              let image = UIImage(data: data) else { return nil }
        images.setObject(image, forKey: key, cost: Int(pixels * pixels * 4))
        return image
    }
}

struct Portrait: View {
    let parts: [UInt32]
    let size: CGFloat
    var photo: String? = nil
    var preview: Data? = nil
    @Environment(\.portraitSource) private var source
    private var identity: String { photo ?? "\(parts)" }
    @State private var loaded = ""
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.reply
            if loaded == identity, let image {
                Image(uiImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "person.fill").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(.primary.opacity(0.12), lineWidth: 1))
        .accessibilityHidden(true)
        .task(id: identity) {
            let key = identity
            var result: UIImage?
            if let photo {
                result = await PortraitCache.shared.photo(id: photo, source: source, preview: preview)
            }
            if result == nil {
                result = await PortraitCache.shared.image(parts: parts, pixels: size <= 64 ? 192 : 480)
            }
            guard !Task.isCancelled else { return }
            image = result
            loaded = key
        }
    }
}

struct AvatarEditor: View {
    private static let slots = avatarSlots()
    private static let presets = avatarPresets()
    private static let cheeks = 11
    private static let mobCheeks = 6
    private static let order = [-1, 9, cheeks, 0, 6, 1, 7, 8, 2, 5, 3, 4, 10]
    private static let styles = mobStyles()
    private static let palette = mobPalette()
    private static let channels = ["絵柄", "肌・体", "服・装備", "目・飾り", "背景", "髪色"]
    private let mobName: String?
    private let original: [UInt32]
    private let apply: ([UInt32]) -> Void
    @State private var parts: [UInt32]
    @State private var slot: Int
    @State private var alternate: [UInt32]
    private static func usesMobStyle(_ parts: [UInt32]) -> Bool {
        parts.count != slots.count
    }

    private var isMob: Bool { Self.usesMobStyle(parts) }

    private func options(for index: Int) -> AvatarSlot {
        if !isMob { return Self.slots[index] }
        return index == Self.mobCheeks ? Self.slots[Self.cheeks] : Self.palette
    }

    private var tabs: [Int] {
        if !isMob { return Self.order }
        return Self.styles[Int(parts[0])].hasHair ? [-1, 1, Self.mobCheeks, 2, 3, 4, 5] : [-1, 1, 2, 3, 4]
    }

    private func label(_ index: Int) -> String {
        if isMob && index < Self.channels.count { return Self.channels[max(index, 0)] }
        return index < 0 ? "見本" : options(for: index).name
    }
    @Environment(\.dismiss) private var dismiss

    init(parts: [UInt32], mobName: String? = nil, showCheeks: Bool = false, apply: @escaping ([UInt32]) -> Void) {
        self.mobName = mobName
        let mob = Self.usesMobStyle(parts)
        _alternate = State(initialValue: mob ? Self.presets[0] : Self.styles[0].parts)
        let cheekSlot = mob ? Self.mobCheeks : Self.cheeks
        _slot = State(initialValue: showCheeks && parts.indices.contains(cheekSlot) ? cheekSlot : -1)
        original = parts
        self.apply = apply
        _parts = State(initialValue: parts)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if mobName == nil {
                    Picker("作り方", selection: Binding(get: { isMob }, set: { value in
                        if value != isMob {
                            let previous = parts
                            parts = alternate
                            alternate = previous
                            slot = -1
                        }
                    })) {
                        Text("パーツを組み合わせる").tag(false)
                        Text("モブアイコン").tag(true)
                    }.pickerStyle(.segmented).padding(.horizontal, 16)
                }
                HStack(spacing: 24) {
                    Portrait(parts: parts, size: 146)
                    VStack(spacing: 10) {
                        Portrait(parts: parts, size: 40)
                        Text("本編サイズ").font(.caption).foregroundStyle(.secondary)
                        Button("元に戻す") {
                            if Self.usesMobStyle(original) != isMob { alternate = parts }
                            parts = original
                            slot = -1
                        }
                            .font(.footnote).disabled(parts == original)
                    }
                }.padding(.top, 8)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tabs, id: \.self) { index in
                            Button {
                                slot = index
                            } label: {
                                Text(label(index))
                                    .font(.subheadline.bold()).padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .foregroundStyle(slot == index ? Color.onAccent : Color.primary)
                                    .background(slot == index ? Color.pine : Color.surface, in: Capsule())
                            }
                            .accessibilityAddTraits(slot == index ? .isSelected : [])
                        }
                    }.padding(.horizontal, 16)
                }.id(isMob)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 10)], spacing: 10) {
                        if isMob && slot < 0 {
                            ForEach(Self.styles.indices, id: \.self) { i in
                                let style = Self.styles[i]
                                choice(style.parts, label: style.name, color: nil)
                            }
                        } else if slot < 0 {
                            ForEach(Self.presets.indices, id: \.self) { i in
                                choice(Self.presets[i], label: "見本 \(i + 1)", color: nil)
                            }
                        } else {
                            let section = options(for: slot)
                            ForEach(section.labels.indices, id: \.self) { i in
                                choice(replacing(i), label: section.labels[i],
                                       color: section.colors.isEmpty ? nil : section.colors[i])
                            }
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 16)
                }.id(slot).id(isMob)
            }
            .background(Color.paper)
            .navigationTitle(mobName ?? "人物アイコン").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("決定") { apply(parts); dismiss() } }
            }
        }.readingAppearance()
    }

    private func replacing(_ index: Int) -> [UInt32] {
        var result = parts
        guard result.indices.contains(slot) else { return result }
        result[slot] = UInt32(index)
        return result
    }

    private func choice(_ value: [UInt32], label: String, color: UInt32?) -> some View {
        let selected = isMob && slot < 0 ? value.first == parts.first : value == parts
        return Button { parts = value } label: {
            VStack(spacing: 6) {
                if let rgb = color {
                    Circle().fill(Color(red: Double(rgb >> 16) / 255,
                                        green: Double((rgb >> 8) & 255) / 255,
                                        blue: Double(rgb & 255) / 255))
                        .frame(width: 44, height: 44)
                        .overlay(Circle().stroke(.primary.opacity(0.12)))
                } else {
                    Portrait(parts: value, size: 64)
                }
                Text(label).font(.caption.bold())
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(selected ? Color.pine : Color.clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
