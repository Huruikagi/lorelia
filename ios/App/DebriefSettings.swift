#if LORELIA_DEBRIEF
import SwiftUI
import UniformTypeIdentifiers

private struct DebriefExport: FileDocument, Identifiable {
    static let type = UTType(filenameExtension: "jsonl") ?? .plainText
    static let readableContentTypes = [type]
    let id = UUID()
    let preview: String
    init(rows: [DebriefRecord]) throws { preview = try DebriefRecord.jsonLines(rows) }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(preview.utf8))
    }
}

private struct ExportPreview: View {
    let snapshot: DebriefExport
    @State private var exporting = false
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("下の内容がそのままファイルに入ります。識別につながる情報がないか確認してください。")
                    .font(.callout)
                ScrollView {
                    Text(snapshot.preview).font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if failed { Text("書き出せませんでした。").foregroundStyle(Color.warningText) }
                Button("内容を確認して保存先を選ぶ") { exporting = true }
                    .buttonStyle(.borderedProminent)
            }.padding()
            .navigationTitle("JSONLの確認").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .fileExporter(isPresented: $exporting, document: snapshot, contentType: DebriefExport.type,
                          defaultFilename: "lorelia-debrief.jsonl") { result in
                if case .failure = result { failed = true } else { dismiss() }
            }
        }
    }
}

private extension DebriefRecord {
    var title: String { turnLabel(turn) + (rewrite ? "（再生成）" : "") }
    var searchLabel: String {
        guard searched else { return "なし" }
        guard let sceneHits, let sectionHits else { return "要求不正" }
        return "場面 \(sceneHits) ／ 見出し \(sectionHits)"
    }
}

private struct DebriefDetail: View {
    let row: DebriefRecord
    var body: some View {
        List {
            Section("診断の結果") {
                LabeledContent("状態", value: row.status.label)
                LabeledContent("実行モード", value: row.mode.label)
                LabeledContent("モデル", value: row.model)
                LabeledContent("ビルド", value: row.build)
                LabeledContent("プロンプト", value: row.promptVersion)
            }
            Section("本編の実測値") {
                LabeledContent("検索で返した件数", value: row.searchLabel)
                LabeledContent("自動再試行", value: row.retried ? "あり" : "なし")
                LabeledContent("検証", value: row.checks.map(\.rawValue).joined(separator: " → "))
            }
            Section("トークン数") {
                ForEach(row.storyUsage.indices, id: \.self) { i in
                    LabeledContent("本編 \(i+1)回目", value: row.storyUsage[i].label)
                }
                LabeledContent("診断", value: row.status == .skipped ? "未実行" : row.reviewUsage.label)
            }
            ForEach(row.findings.indices, id: \.self) { index in
                let item = row.findings[index]
                Section("仮説 \(index + 1)　" + item.label("target")) {
                    LabeledContent("分類", value: item.label("category"))
                    LabeledContent("重要度", value: item.label("severity"))
                    LabeledContent("観察", value: item.label("observation"))
                    LabeledContent("影響", value: item.label("impact"))
                    LabeledContent("改善案", value: item.label("suggestion"))
                }
            }
        }.navigationTitle(row.title).navigationBarTitleDisplayMode(.inline)
    }
}

struct DebriefSettings: View {
    @ObservedObject var book: Book
    @ObservedObject var center: DebriefCenter
    @State private var proposed: DebriefMode?
    @State private var clearing = false
    @State private var preview: DebriefExport?
    @State private var exportError = false

    private var repeats: [String] {
        let groups = Dictionary(grouping: center.rows.flatMap(\.findings)) {
            $0.label("target") + "・" + $0.label("observation")
        }
        return groups.filter { $0.value.count > 1 }.sorted { $0.value.count > $1.value.count }
            .prefix(5).map { "\($0.key)　\($0.value.count)件" }
    }

    var body: some View {
        Form {
            Section {
                Picker("実行モード", selection: Binding(get: { center.mode }, set: { mode in
                    if mode == .off { center.setMode(.off) }
                    else if mode != center.mode { proposed = mode }
                })) {
                    ForEach(DebriefMode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
                }
                if center.running > 0 {
                    HStack { ProgressView(); Text("\(center.running)件を診断中") }
                }
                if center.mode == .manual {
                    if let item = center.pending {
                        Button(item.title + "を診断する") { center.runManual(session: book.vault.session) }
                            .disabled(!book.consent)
                    } else { Text("次の本編生成後に実行できます。").foregroundStyle(.secondary) }
                }
            } header: { Text("AIデブリーフィング") }
              footer: {
                Text("本編の保存や検証後に最大1回、追加の利用枠を使います。異常時は検証エラーや検索の該当なしが対象です。手動では直近の資料を次の本編生成まで、最長10分間メモリに保持します。")
              }
            if !repeats.isEmpty {
                Section("繰り返し出た指摘") {
                    ForEach(repeats, id: \.self) { Text($0).font(.callout) }
                }
            }
            Section {
                if center.storageFailed || exportError {
                    Text("診断記録を扱えませんでした。").foregroundStyle(Color.warningText)
                }
                Button("JSONLを確認して書き出す", systemImage: "square.and.arrow.up") {
                    do { preview = try DebriefExport(rows: center.rows) }
                    catch { exportError = true }
                }.disabled(center.rows.isEmpty)
                Button("診断記録をすべて削除", systemImage: "trash", role: .destructive) { clearing = true }
                    .disabled(center.rows.isEmpty && center.running == 0 && center.pending == nil && !center.storageFailed)
            } footer: {
                Text("このアカウントの最新200件を端末内に保存します。所見は選択式の仮説です。原文・認証情報は記録せず、開発者にも自動送信しません。")
            }
            Section("診断記録　\(center.rows.count)件") {
                ForEach(center.rows) { row in
                    NavigationLink { DebriefDetail(row: row) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title + "　" + row.status.label)
                            Text(row.date.formatted() + "　" + row.model).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("開発者設定")
        .task { await center.refresh() }
        .sheet(item: $preview) { ExportPreview(snapshot: $0) }
        .alert("AIデブリーフィングを有効にしますか？",
               isPresented: Binding(get: { proposed != nil }, set: { if !$0 { proposed = nil } }),
               presenting: proposed) { mode in
            Button(mode.label + "で有効にする") { center.setMode(mode) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("診断のたびに本編の指示・資料（設定、履歴、非公開記録を含む）、入力、応答、検索と再試行、検証結果をOpenAIへ再送します。追加の利用枠を使い、設定によってはクレジットを消費します。")
        }
        .confirmationDialog("実行中の診断と手動用の資料も破棄します。", isPresented: $clearing, titleVisibility: .visible) {
            Button("すべて削除", role: .destructive) { Task { await center.clear() } }
        }
    }
}
#endif
