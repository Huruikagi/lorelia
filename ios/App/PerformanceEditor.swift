import SwiftUI

// The same labels stay readable in the original text, search results and rewrites.
enum PerformanceCue: String, CaseIterable {
    case speech = "台詞", action = "行動", thought = "心の声", free = "自由"

    var marker: String { "【\(rawValue)】" }

    func appending(to text: String) -> String {
        if let empty = Self.allCases.first(where: { text.hasSuffix($0.marker) }) {
            return String(text.dropLast(empty.marker.count)) + marker
        }
        return text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + marker
    }

    static func valid(_ text: String) -> Bool {
        guard text.count <= 2000 else { return false }
        let content = allCases.reduce(text) { $0.replacingOccurrences(of: $1.marker, with: "") }
        return !content.trimmed.isEmpty
    }
}

struct DraftWarning: View {
    @ObservedObject var book: Book

    var body: some View {
        Group {
            if book.draft.count > 2000 {
                Text("台詞や行動は印を含めて2,000字以内で入力してください。")
            } else if book.direction.count > 500 {
                Text("演出は500字以内で入力してください。")
            }
        }.font(.caption).foregroundStyle(Color.warningText)
    }
}

private struct DirectionField: View {
    @Binding var text: String

    var body: some View {
        Section {
            TextField("例　返事を急がず、二人の沈黙を丁寧に描いて", text: $text, axis: .vertical)
                .lineLimit(2...6)
            if !text.isEmpty {
                Button("演出を外す", systemImage: "xmark.circle") { text = "" }
            }
        } header: {
            HStack {
                Text("今回だけの演出")
                Spacer()
                Text("\(text.count) / 500").monospacedDigit()
                    .foregroundStyle(text.count > 500 ? Color.warningText : Color.secondary)
            }
        } footer: {
            Text("演出は今回の応答だけに使います。あなたの発言や履歴には残りません。")
        }
    }
}

struct PerformanceEditor: View {
    @ObservedObject var book: Book
    @FocusState private var writing: Bool

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], spacing: 8) {
                    ForEach(PerformanceCue.allCases, id: \.self) { cue in
                        Button {
                            book.draft = cue.appending(to: book.draft)
                            writing = true
                        } label: {
                            Text(cue.rawValue).font(.subheadline).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityLabel("\(cue.rawValue)を末尾に追加")
                    }
                }
                TextField("あなたの台詞や行動", text: $book.draft, axis: .vertical)
                    .lineLimit(4...10).focused($writing)
            } header: {
                HStack {
                    Text("演技の下書き")
                    Spacer()
                    Text("\(book.draft.count) / 2,000").monospacedDigit()
                }
            } footer: {
                Text("末尾に印を追加します。次の印までが同じ区分です。心の声は相手に聞こえない内心としてAIに伝えます。印を使わず自由にも書けます。")
            }
            DirectionField(text: $book.direction)
            DraftWarning(book: book)
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("演技と演出")
    }
}

struct RewriteEditor: View {
    @ObservedObject var book: Book

    var body: some View {
        Form {
            if let last = book.story?.messages.dropLast().last, last.role == "user" {
                Section("そのまま使う入力") { Text(last.content).lineSpacing(4) }
            }
            DirectionField(text: $book.rewriteDirection)
            Section {
                Button("再生成する", systemImage: "arrow.clockwise") {
                    book.panel = nil
                    book.play(rewrite: true)
                }.disabled(!book.canGenerate || book.rewriteDirection.count > 500)
            } footer: {
                Text("成功すると直前の応答と自動更新した設定が置き換わります。ターンは進みません。次の下書きはそのまま残ります。")
            }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("直前の応答を再生成")
    }
}
