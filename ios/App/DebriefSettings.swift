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

extension DebriefRecord {
    var title: String {
        operation.label + (turn.map { "・" + turnLabel($0) } ?? "") + (rewrite ? "（再生成）" : "")
    }
    var searchLabel: String {
        guard searched else { return "なし" }
        guard let sceneHits, let sectionHits else { return "要求不正" }
        return "場面 \(sceneHits) ／ 見出し \(sectionHits)"
    }
}

private extension GenerationCheck {
    var label: String {
        switch self {
        case .saved: "保存完了"
        case .clarification: "確認の質問"
        case .preview: "プレビュー作成"
        case .suggested: "候補を取得"
        case .invalidSearch: "検索要求が不正"
        case .invalidDice: "判定条件が不正"
        case .invalidAttribute: "数値・状態の変更が不正"
        case .invalidInventory: "持ち物や装備の変更が不正"
        case .invalidPayment: "通貨や入出金が不正"
        case .invalidRecord: "場面の記録が不正"
        case .timelineMismatch: "作中日時が不一致"
        case .invalidWorld: "設定の検証に失敗"
        case .empty: "本文なし"
        case .invalidRevision: "世界の修正案を読み取れず"
        case .invalidPage: "ページの修正案を読み取れず"
        case .invalidExpansion: "新規・追記案の検証に失敗"
        case .invalidSuggestions: "候補を読み取れず"
        case .invalidInterlude: "幕間の本文が不正"
        }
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
            Section("生成の実測値") {
                if row.operation == .scene {
                    LabeledContent("検索で返した件数", value: row.searchLabel)
                    LabeledContent("自動再試行", value: row.retried ? "あり" : "なし")
                }
                LabeledContent("検証", value: row.checks.map(\.label).joined(separator: " → "))
            }
            Section("トークン数") {
                ForEach(row.storyUsage.indices, id: \.self) { i in
                    LabeledContent("生成 \(i+1)回目", value: row.storyUsage[i].label)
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

struct DebriefTargets: View {
    @ObservedObject var center: DebriefCenter
    @State private var proposed: DebriefTarget?

    var body: some View {
        Form {
            Section {
                ForEach(DebriefTarget.allCases, id: \.self) { target in
                    Toggle(isOn: Binding(get: { center.targets.contains(target) }, set: { enabled in
                        if enabled { proposed = target }
                        else { center.setTarget(target, enabled: false) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(target.label)
                            Text(target.materials).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("生成の種類と再送する資料") }
              footer: {
                Text("実行モードが無効の間は送信・記録しません。対象を外すと進行中の診断を中止し、手動用の資料も破棄します。")
              }
        }
        .navigationTitle("診断対象").navigationBarTitleDisplayMode(.inline)
        .alert("診断対象に追加しますか？",
               isPresented: Binding(get: { proposed != nil }, set: { if !$0 { proposed = nil } }),
               presenting: proposed) { target in
            Button("追加する") { center.setTarget(target, enabled: true) }
            Button("キャンセル", role: .cancel) {}
        } message: { target in
            Text("「\(target.label)」の診断時に、\(target.materials)のうち実際に使った内容と、指示・応答・検証結果をOpenAIへ再送します。追加の利用枠を使い、設定によってはクレジットを消費します。")
        }
    }
}

struct DebriefSettings: View {
    @ObservedObject var book: Book
    @ObservedObject var center: DebriefCenter
    @State private var proposed: DebriefMode?
    @State private var clearing = false
    @State private var preview: DebriefExport?
    @State private var exportError = false

    private var selection: String {
        if center.targets.isEmpty { return "選択なし" }
        if center.targets == [.scene] { return "本編のみ" }
        if center.targets.count == DebriefTarget.allCases.count { return "すべて" }
        return "\(center.targets.count)種類"
    }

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
                NavigationLink {
                    DebriefTargets(center: center)
                } label: {
                    LabeledContent("診断対象", value: selection)
                }
                if center.running > 0 {
                    HStack { ProgressView(); Text("\(center.running)件を診断中") }
                }
                if center.mode == .manual {
                    if let item = center.pending {
                        Button(item.title + "を診断する") { center.runManual(session: book.vault.session) }
                            .disabled(!book.consent)
                    } else { Text("対象の生成後に実行できます。").foregroundStyle(.secondary) }
                }
            } header: { Text("AIデブリーフィング") }
              footer: {
                Text("対象の生成ごとに最大1回、追加の利用枠を使います。異常時は読み取り・検証の失敗や検索の該当なしが対象です。手動では次の対象の生成まで、最長10分間だけ資料をメモリに保持します。")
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
            Text("診断対象は「\(selection)」です。選んだ生成で実際に使った指示・入力・資料（設定、履歴、非公開記録を含む場合があります）、応答、検索・再試行と検証結果をOpenAIへ再送します。追加の利用枠を使い、設定によってはクレジットを消費します。")
        }
        .confirmationDialog("実行中の診断と手動用の資料も破棄します。", isPresented: $clearing, titleVisibility: .visible) {
            Button("すべて削除", role: .destructive) { Task { await center.clear() } }
        }
    }
}
#endif
