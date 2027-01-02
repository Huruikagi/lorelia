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

struct DialoguePreview: View {
    private static let cast: SceneCast = {
        var cast = SceneCast()
        let presets = avatarPresets()
        cast.names["ミナ・レイン"] = presets[5]
        cast.shortNames["ミナ・レイン"] = "ミナ"
        cast.playerName = "ルカ"
        cast.player = presets[0]
        return cast
    }()
    private static let pages = ["ミナ・レイン", "北門", "白銀騎士団"].map {
        WikiPage(id: $0, title: $0, category: "見本", shortName: "", avatar: [], photo: nil, sections: [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("プレビュー", systemImage: "text.book.closed")
                .font(.caption.bold()).foregroundStyle(Color.pine)
            Dialogue(text: TranscriptLinks.annotate("ミナ・レイン：「北門で白銀騎士団が待ってるよ」\n遠くで鐘が鳴った。",
                                                      pages: Self.pages, turn: 0), cast: Self.cast)
            Dialogue(text: TranscriptLinks.annotate("「北門だね」\n私はそっと扉を開けた。",
                                                      pages: Self.pages, turn: 0), cast: Self.cast, player: true)
        }
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .padding(16)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.secondary.opacity(0.25)))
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
    static let quietLink = adaptive(0x365651, 0xB3D8CD)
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
    static let portraitSize = "display.portraitSize"
    static let playerPortrait = "display.playerPortrait"
    static let speakerNames = "display.speakerNames"
    static let speakerPosition = "display.speakerPosition"
    static let subtleLinks = "display.subtleLinks"
}

enum PortraitSize: String, CaseIterable {
    case small, standard, large

    var title: String {
        switch self {
        case .small: "小"
        case .standard: "標準"
        case .large: "大"
        }
    }

    var points: CGFloat {
        switch self {
        case .small: 32
        case .standard: 40
        case .large: 52
        }
    }
}

enum SpeakerPosition: String, CaseIterable {
    case hidden, inline, below

    var title: String {
        switch self {
        case .hidden: "非表示"
        case .inline: "台詞の前"
        case .below: "アイコンの下"
        }
    }
}

enum TermStyle: String, CaseIterable {
    case standard = "標準", subtle = "控えめ", off = "オフ"

    func apply(to source: AttributedString) -> AttributedString {
        guard self != .standard else { return source }
        var text = source
        for run in source.runs where run.link != nil {
            text[run.range].underlineStyle = nil
            if self == .off {
                text[run.range].link = nil
            } else {
                text[run.range].foregroundColor = Color.quietLink
            }
        }
        return text
    }
}

struct DialoguePreferences: DynamicProperty {
    @AppStorage(DisplayKey.portraits) var portraits = true
    @AppStorage(DisplayKey.portraitSize) var size = PortraitSize.standard
    @AppStorage(DisplayKey.playerPortrait) var player = false
    @AppStorage(DisplayKey.speakerNames) private var legacyInline: Bool?
    @AppStorage(DisplayKey.speakerPosition) private var position: SpeakerPosition?

    var names: SpeakerPosition {
        get { position ?? legacyInline.map { $0 ? .inline : .hidden } ?? .below }
        nonmutating set { position = newValue }
    }

    // Retain the old enable switch so existing "off" preferences still work.
    @AppStorage(DisplayKey.terms) var terms = true
    @AppStorage(DisplayKey.subtleLinks) var subtle = true

    var style: TermStyle {
        get { terms ? (subtle ? .subtle : .standard) : .off }
        nonmutating set {
            subtle = newValue == .subtle
            terms = newValue != .off
        }
    }

    var isDefault: Bool { portraits && !player && names == .below && size == .standard && style == .subtle }

    func reset() {
        portraits = true
        player = false
        names = .below
        size = .standard
        style = .subtle
    }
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
    enum Style { case prose, player, speech }
    let style: Style
    private var player: Bool { style == .player }

    @Environment(\.storyType) private var type
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ScaledMetric(relativeTo: .callout) private var playerSize: CGFloat = 16

    init(_ text: String, player: Bool = false) {
        self.init(AttributedString(text), player: player)
    }

    init(_ text: AttributedString, player: Bool = false) {
        self.init(text, style: player ? .player : .prose)
    }

    init(_ text: AttributedString, style: Style) {
        self.text = text
        self.style = style
    }

    private var inset: EdgeInsets {
        switch style {
        case .prose: EdgeInsets()
        case .player: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        case .speech: EdgeInsets(top: 12, leading: 6, bottom: 12, trailing: 12)
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .prose: .clear
        case .player: .reply
        case .speech: .surface
        }
    }

    private var font: Font {
        if type.size == .standard { return player ? .callout : .body }
        return .system(size: (player ? playerSize : bodySize) * type.size.factor)
    }

    var body: some View {
        Text(text)
            .font(font)
            .lineSpacing(max(0, type.gap.points - (player ? 6 : style == .speech ? 1 : 0)))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(inset)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: player ? .trailing : .leading)
    }
}

struct DisplaySettings: View {
    @AppStorage(DisplayKey.theme) private var theme = ReadingTheme.system
    @AppStorage(DisplayKey.size) private var size = ReadingSize.standard
    @AppStorage(DisplayKey.gap) private var gap = ReadingGap.standard
    private var dialogue = DialoguePreferences()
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
                Toggle("本編と履歴の人物アイコン", isOn: dialogue.$portraits)
                    .font(.headline)
                if dialogue.portraits {
                    control("アイコンの大きさ", choices: PortraitSize.allCases, selection: dialogue.$size, title: \.title)
                    Toggle("自分の発言に主人公のアイコンを表示", isOn: dialogue.$player)
                    control("話者名", choices: SpeakerPosition.allCases,
                            selection: Binding(get: { dialogue.names }, set: { dialogue.names = $0 }), title: \.title)
                    if dialogue.names == .below {
                        Text("アイコンの下には人物ページの短縮名を表示します。空欄のときはページ名、モブは登録名を使います。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    control("本編の用語リンク", choices: TermStyle.allCases,
                            selection: Binding(get: { dialogue.style }, set: { dialogue.style = $0 }), title: \.rawValue)
                    Text("「控えめ」は下線を消します。人物ページがある顔は、本編でも履歴でもタップするとその場面の設定を開けます。「オフ」にすると顔のリンクも無効になります。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                DialoguePreview()
                    .environment(\.storyType, StoryType(size: size, gap: gap))
                Text("設定はこの端末のすべての世界で使います。文字サイズはiPhoneの設定が基準です。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("初期設定に戻す", systemImage: "arrow.counterclockwise") {
                    theme = .system
                    size = .standard
                    gap = .standard
                    dialogue.reset()
                }.disabled(theme == .system && size == .standard && gap == .standard && dialogue.isDefault)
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
