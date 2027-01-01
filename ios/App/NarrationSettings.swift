import SwiftUI

extension Narration {
    static let styleLimit = 1_000
}

struct NarrationSettings: View {
    @ObservedObject var book: Book
    @State var draft: Narration
    @State private var failed = false

    private var tooLong: Bool { draft.style.count > Narration.styleLimit }

    var body: some View {
        Form {
            Section {
                Picker("一度に読む量", selection: $draft.length) {
                    Text("さくさく").tag(SceneLength.brisk)
                    Text("じっくり").tag(SceneLength.balanced)
                    Text("たっぷり").tag(SceneLength.immersive)
                }.pickerStyle(.segmented)
                Label("本文の目安　" + sceneLengthGuide(length: draft.length), systemImage: "text.alignleft")
                    .font(.callout).foregroundStyle(Color.pine)
            } header: {
                Text("一度に読む量")
            } footer: {
                Text("長いほど生成時間や利用量が増えることがあります。あなたの返事や判断が必要なところで、短くても止まるようにします。")
            }
            Section {
                TextField("例　会話は軽快に。気持ちは目線や手の動きで伝えてほしい。", text: $draft.style, axis: .vertical)
                    .lineLimit(4...10)
                if !draft.style.isEmpty {
                    Button("指示を消す", systemImage: "xmark.circle") { draft.style = "" }
                }
            } header: {
                HStack {
                    Text("語り口や描写の好み")
                    Spacer()
                    Text("\(draft.style.count) / \(Narration.styleLimit)").monospacedDigit()
                        .foregroundStyle(tooLong ? Color.warningText : Color.secondary)
                }
            } footer: {
                Text("空欄なら追加の指示は送りません。「今回だけの演出」で別の希望を書いたときは、その部分だけ演出を優先します。")
            }
            Section {
                Text("この端末の同じアカウントで遊ぶすべての世界に適用します。次の本編生成からAIに送り、過去の本文は変えません。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.listRowBackground(Color.clear)
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("本編の分量と語り口")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do {
                        try book.saveNarration(draft)
                        book.panel = nil
                    } catch { failed = true }
                }.disabled(tooLong)
            }
        }
        .alert("設定を保存できませんでした", isPresented: $failed) { Button("閉じる") {} }
    }
}
