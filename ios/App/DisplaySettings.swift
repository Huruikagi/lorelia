import SwiftUI

enum ReadingTheme: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: "システム"
        case .light: "ライト"
        case .dark: "ダーク"
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        }
    }
}

enum ReadingSize: String, CaseIterable {
    case small, standard, large, extra

    var title: String {
        switch self {
        case .small: "小"
        case .standard: "標準"
        case .large: "大"
        case .extra: "特大"
        }
    }

    var factor: CGFloat {
        switch self {
        case .small: 15 / 17
        case .standard: 1
        case .large: 20 / 17
        case .extra: 23 / 17
        }
    }
}

enum ReadingGap: String, CaseIterable {
    case narrow, standard, wide

    var title: String {
        switch self {
        case .narrow: "狭い"
        case .standard: "標準"
        case .wide: "広い"
        }
    }

    var points: CGFloat {
        switch self {
        case .narrow: 3
        case .standard: 8
        case .wide: 14
        }
    }
}

struct StoryType: Equatable {
    var size: ReadingSize = .standard
    var gap: ReadingGap = .standard
}

private struct StoryTypeKey: EnvironmentKey {
    static let defaultValue = StoryType()
}

extension EnvironmentValues {
    var storyType: StoryType {
        get { self[StoryTypeKey.self] }
        set { self[StoryTypeKey.self] = newValue }
    }
}

extension Color {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let paper = adaptive(0xF9F6F0, 0x10191C)
    static let surface = adaptive(0xFFFFFF, 0x1D2A2E)
    static let pine = adaptive(0x0F524F, 0x8CD9C6)
    static let reply = adaptive(0xE4EAE4, 0x223D3C)
    static let warningText = adaptive(0xA73029, 0xFF9C92)
    static let cover = adaptive(0x0F524F, 0x205952)
    static let onAccent = adaptive(0xFFFFFF, 0x102522)
}

enum DisplayKey {
    static let theme = "display.theme"
    static let size = "display.size"
    static let gap = "display.gap"
    static let terms = "display.terms"
    static let portraits = "display.portraits"
}

// Each presentation has its own preferred color scheme. AppStorage keeps
// open sheets and the story behind them in sync without rebuilding Book.
private struct ReadingAppearance: ViewModifier {
    @AppStorage(DisplayKey.theme) var theme = ReadingTheme.system
    @AppStorage(DisplayKey.size) var size = ReadingSize.standard
    @AppStorage(DisplayKey.gap) var gap = ReadingGap.standard

    func body(content: Content) -> some View {
        content
            .environment(\.storyType, StoryType(size: size, gap: gap))
            .tint(.pine)
            .preferredColorScheme(theme.scheme)
    }
}

extension View {
    func readingAppearance() -> some View { modifier(ReadingAppearance()) }
}

struct StoryText: View {
    let text: AttributedString
    var player = false
    @Environment(\.storyType) private var type
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ScaledMetric(relativeTo: .callout) private var playerSize: CGFloat = 16

    init(_ text: String, player: Bool = false) {
        self.init(AttributedString(text), player: player)
    }

    init(_ text: AttributedString, player: Bool = false) {
        self.text = text
        self.player = player
    }

    private var font: Font {
        if type.size == .standard { return player ? .callout : .body }
        return .system(size: (player ? playerSize : bodySize) * type.size.factor)
    }

    var body: some View {
        Text(text)
            .font(font)
            .lineSpacing(player ? max(0, type.gap.points - 6) : type.gap.points)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(player ? 14 : 0)
            .background(player ? Color.reply : Color.clear, in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: player ? .trailing : .leading)
    }
}

struct DisplaySettings: View {
    @AppStorage(DisplayKey.theme) private var theme = ReadingTheme.system
    @AppStorage(DisplayKey.size) private var size = ReadingSize.standard
    @AppStorage(DisplayKey.gap) private var gap = ReadingGap.standard
    @AppStorage(DisplayKey.terms) private var terms = true
    @AppStorage(DisplayKey.portraits) private var portraits = true
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("カラーテーマ").font(.headline)
                    themeOptions
                    if theme == .system {
                        Text("iPhoneの外観に合わせて切り替えます。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                control("文字サイズ", choices: ReadingSize.allCases, selection: $size, title: \.title)
                control("行間", choices: ReadingGap.allCases, selection: $gap, title: \.title)
                VStack(alignment: .leading, spacing: 14) {
                    Label("プレビュー", systemImage: "text.book.closed")
                        .font(.caption.bold()).foregroundStyle(Color.pine)
                    StoryText("北門の向こうで、鐘が三度鳴った。\n霧の中から、小さな灯りがこちらへ近づいてくる。")
                    StoryText("「約束の時間だね」\n私はそっと門を押し開けた。", player: true)
                }
                .environment(\.storyType, StoryType(size: size, gap: gap))
                .padding(16)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 18))
                Text("文字サイズはiPhoneの設定を基準に調整します。本編と履歴の本文、あなたの台詞や行動に反映されます。この端末ではどの世界でも同じ設定で読めます。")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("本編と履歴の人物アイコン", isOn: $portraits)
                Toggle("本編の用語リンク", isOn: $terms)
                Button("初期設定に戻す", systemImage: "arrow.counterclockwise") {
                    theme = .system
                    size = .standard
                    gap = .standard
                    terms = true
                    portraits = true
                }.disabled(theme == .system && size == .standard && gap == .standard && terms && portraits)
            }.padding(20)
        }
        .background(Color.paper)
        .navigationTitle("表示設定")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var themeOptions: some View {
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(ReadingTheme.allCases, id: \.self) { option in
                let selected = option == theme
                Button { theme = option } label: {
                    VStack(spacing: 8) {
                        Image(systemName: option.symbol).font(.title2)
                        Text(option.title).font(.subheadline.bold())
                    }
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .padding(.vertical, 6)
                    .background(selected ? Color.reply : Color.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke(selected ? Color.pine : Color.secondary.opacity(0.2), lineWidth: selected ? 2 : 1))
                }.buttonStyle(.plain)
                    .foregroundStyle(selected ? Color.pine : Color.primary)
                    .accessibilityLabel(option == .system ? "システムに合わせる" : option.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func control<T: Hashable>(_ label: String, choices: [T], selection: Binding<T>,
                                      title: KeyPath<T, String>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.headline)
            Picker(label, selection: selection) {
                ForEach(choices, id: \.self) { choice in Text(choice[keyPath: title]).tag(choice) }
            }.pickerStyle(.segmented)
        }
    }
}
