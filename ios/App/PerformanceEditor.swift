import SwiftUI

struct DraftWarning: View {
    @ObservedObject var book: Book

    var body: some View {
        Group {
            if book.draft.count > 2000 {
                Text("台詞や行動は括弧を含めて2,000字以内で入力してください。")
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

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    ForEach(PerformanceCue.allCases, id: \.self) { cue in
                        Button {
                            book.draftCursor.insert(cue, draft: $book.draft)
                        } label: {
                            Text(cue == .speech ? "「台詞」" : "（心の声）").frame(maxWidth: .infinity, minHeight: 30)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("\(cue.rawValue)の括弧を挿入")
                    }
                }
                if let clock = book.story?.world?.timeline, !clock.at.isEmpty {
                    NavigationLink {
                        TimeAdvance(book: book, clock: clock)
                    } label: {
                        if let command = book.advance {
                            AdvancePreview(clock: clock, command: command).font(.footnote)
                        } else {
                            Label("時間や待ちたい出来事を指定", systemImage: "clock")
                        }
                    }
                }
                DraftField(text: $book.draft, cursor: book.draftCursor, expanded: true)
                    .overlay(alignment: .topLeading) {
                        if book.draft.isEmpty {
                            Text("「信じてるよ」そう言って笑う。\n（本当は少し怖い）")
                                .foregroundStyle(.tertiary).padding(9).allowsHitTesting(false)
                        }
                    }
            } header: {
                HStack {
                    Text("演技の下書き")
                    Spacer()
                    Text("\(book.draft.count) / 2,000").monospacedDigit()
                }
            } footer: {
                Text("短い返事や行動はそのまま書けます。「台詞」と一緒に書くと、括弧の外は地の文になります。（心の声）は相手に聞こえない内心としてAIに伝えます。")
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
                Text("前の判定は引き継ぎません。必要な場合は新たにダイスを振ります。")
            }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("直前の応答を再生成")
    }
}
