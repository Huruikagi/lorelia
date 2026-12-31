import SwiftUI
import UIKit

struct PortraitPrompt {
    private static let defaults: Set<String> = ["基本情報", "性別", "年齢", "容姿"]
    let name: String
    let sections: [WikiSection]

    init(page: WikiPage) {
        name = page.title.trimmed
        sections = page.sections.filter { !$0.heading.trimmed.isEmpty && !$0.body.trimmed.isEmpty }
    }

    var recommended: Set<Int> {
        Set(sections.indices.filter { Self.defaults.contains(sections[$0].heading.trimmed) })
    }

    func text(including selection: Set<Int>) -> String {
        var lines = ["物語の登場人物「\(name)」の顔アイコンを1枚描いてください。"]
        for i in sections.indices where selection.contains(i) {
            let field = sections[i]
            let body = field.body.trimmed.replacingOccurrences(of: "[[", with: "")
                .replacingOccurrences(of: "]]", with: "")
            lines.append("【\(field.heading.trimmed)】\(body)")
        }
        lines.append("正方形の胸から上の構図で、顔を中央に大きく配置してください。円形に切り抜いても髪や顎が欠けないように余白を取り、背景はシンプルにしてください。文字や枠は不要です。")
        return lines.joined(separator: "\n\n")
    }
}

struct PortraitPromptSheet: View {
    private let prompt: PortraitPrompt
    @State private var selected: Set<Int>
    @Environment(\.dismiss) private var dismiss

    init(page: WikiPage) {
        let draft = PortraitPrompt(page: page)
        prompt = draft
        _selected = State(initialValue: draft.recommended)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(prompt.name).font(.headline)
                    Text("名前と構図の指定に、選んだ設定を加えます。次の画面で文章を編集してコピーできます。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !prompt.sections.isEmpty {
                    Section("含める設定") {
                        ForEach(prompt.sections.indices, id: \.self) { i in
                            Toggle(isOn: Binding(get: { selected.contains(i) }, set: { on in
                                if on { selected.insert(i) } else { selected.remove(i) }
                            })) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(prompt.sections[i].heading).font(.headline)
                                    Text(prompt.sections[i].body).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                NavigationLink {
                    PromptReview(text: prompt.text(including: selected)) { dismiss() }
                } label: {
                    Text("文章を確認・編集").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent).padding().background(.regularMaterial)
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("画像生成用の文章").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
        }.readingAppearance()
    }
}

private struct PromptReview: View {
    @State var text: String
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("画風や表情などを自由に書き足せます。人物ページは変わりません。")
                .font(.footnote).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .scrollContentBackground(.hidden).padding(10)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("コピーする文章")
            Text("コピーした文章を、お好きな画像生成サービスに貼り付けてください。Loreliaからの自動送信はありません。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding().background(Color.paper)
        .navigationTitle("文章を確認・編集").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("コピー") {
                    UIPasteboard.general.string = text
                    done()
                }.disabled(text.trimmed.isEmpty)
            }
        }
    }
}
