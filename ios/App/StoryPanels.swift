import SwiftUI

struct StoryPanel: View {
    @ObservedObject var book: Book
    let panel: Book.Panel

    var body: some View {
        NavigationStack {
            Group {
                switch panel {
                case .inventory:
                    if let world = book.story?.world,
                       let history = SharedHistory(local: book.local, story: book.story, book: book) {
                        InventoryView(history: history, world: world, editable: true)
                    }
                case .library: LibraryView(book: book, saves: false)
                case .saves: LibraryView(book: book, saves: true)
                case .narration: NarrationSettings(book: book, draft: book.narration)
                case .dreaming: DreamSettings(book: book, dreams: book.dreams)
                case .preferences: PerformanceSettings(book: book)
                case .display: DisplaySettings()
                case .diagnostics: GenerationDiagnostics(trace: book.lastTrace)
                #if LORELIA_DEBRIEF
                case .debrief:
                    if let center = book.debrief { DebriefSettings(book: book, center: center) }
                #endif
                case .performance: PerformanceEditor(book: book)
                case .advance:
                    if let clock = book.story?.world?.timeline { TimeAdvance(book: book, clock: clock) }
                case .rewrite: RewriteEditor(book: book)
                case .suggestions:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(book.draft.trimmed.isEmpty ? "選んだ候補を下書きに入れます。送信前に編集できます。" : "選ぶと今の下書きを置き換えます。送信前に編集できます。")
                                .font(.callout).foregroundStyle(.secondary)
                            ForEach(book.suggestions, id: \.self) { suggestion in
                                Button {
                                    book.draft = suggestion
                                    book.panel = nil
                                } label: {
                                    HStack {
                                        Text(suggestion).multilineTextAlignment(.leading).foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "arrow.down.left")
                                    }.padding().background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                                }
                            }
                        }.padding(20)
                    }.background(Color.paper).navigationTitle("台詞と行動の候補")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { book.panel = nil }
                }
            }
        }.readingAppearance()
    }
}

private struct PerformanceSettings: View {
    @ObservedObject var book: Book
    @State private var acting: Acting = .natural
    @State private var conflict: Mismatch = .describe
    @State private var chance: Chance = .standard
    @State private var display: DiceDisplay = .hidden
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                Picker("自分の役", selection: $acting) {
                    Text("仕草と心情を任せる").tag(Acting.natural)
                    Text("小さな仕草だけ任せる").tag(Acting.gestures)
                    Text("すべて自分で書く").tag(Acting.playerOnly)
                }.pickerStyle(.inline).labelsHidden()
            } header: { Text("自分の役をAIにどこまで任せる？") }
              footer: { Text("重要な決断は自分で行います。「今回は私の反応は書かないで」など、入力に添えて一度だけ変更できます。") }
            Section {
                Picker("食い違い", selection: $conflict) {
                    Text("作中の描写で気づかせる").tag(Mismatch.describe)
                    Text("目的に沿って行動を補正する").tag(Mismatch.adjust)
                    Text("物語を止めて確認する").tag(Mismatch.ask)
                }.pickerStyle(.inline).labelsHidden()
            } header: { Text("行動が設定と食い違ったら？") }
              footer: { Text("この端末のすべての世界で、次の生成から適用されます。") }
            DiceSettings(chance: $chance, display: $display)
            if failed { Text("設定を保存できませんでした。").foregroundStyle(Color.warningText) }
        }
        .navigationTitle("演技の設定")
        .onAppear {
            acting = book.acting
            conflict = book.mismatch
            chance = book.vault.chance
            display = book.vault.diceDisplay ?? .hidden
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    var updated = book.vault
                    updated.chancePreference = switch chance {
                    case .off: "off"
                    case .rare: "rare"
                    case .standard: "standard"
                    case .bold: "bold"
                    }
                    updated.diceDisplay = display
                    updated.actingPreference = acting == .natural ? "natural" : acting == .gestures ? "gestures" : "player"
                    updated.mismatchPreference = conflict == .describe ? "describe" : conflict == .ask ? "ask" : "adjust"
                    do {
                        try updated.save()
                        book.vault = updated
                        book.panel = nil
                    } catch { failed = true }
                }
            }
        }
    }
}

extension Book {
    var progressTitle: String {
        buildingWorld && pageCount > 0 ? "設定集が\(pageCount)ページできました" : stage
    }
}

struct GenerationProgress: View {
    @ObservedObject var book: Book
    @State private var tip = 0
    private let tips = [
        "設定集では、本文に [[ページ名]] と書くとリンクを張れます。",
        "設定集の＋から人物や場所を追加できます。「自由なページ」で独自の種類も作れます。",
        "世界一覧で「設定をコピー」を選ぶと、同じ舞台で別の役を演じられます。",
        "迷ったときは「候補を見る」。選んだ台詞は送信前に書き換えられます。",
        "大事な選択の前には、好きな名前で手動セーブできます。",
        "本編の途中でも、本のアイコンから舞台設定を修正できます。"
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if !book.buildingWorld || book.pageCount == 0 { ProgressView() }
                Text(book.buildingWorld ? book.stage : book.progressTitle).font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if book.generating { Button("中止") { book.stop() }.fixedSize() }
            }
            if book.limitedTime && book.generating {
                Text("アプリを離れると、長い生成は途中で止まることがあります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if book.buildingWorld {
                if book.pageCount > 0 {
                    ProgressView(value: Double(book.worldUnits), total: 1000)
                        .accessibilityLabel("世界作成の進捗")
                        .accessibilityValue(book.progressTitle)
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        if book.pageCount > 0 { Text(book.progressTitle) }
                        Spacer()
                        Text(book.detail.estimate).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) {
                        if book.pageCount > 0 { Text(book.progressTitle) }
                        Text(book.detail.estimate).foregroundStyle(.secondary)
                    }
                }.font(.caption.monospacedDigit())
                Label("ヒント　" + tips[tip], systemImage: "lightbulb")
                    .font(.footnote).foregroundStyle(Color.pine)
                    .task {
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .seconds(6)) } catch { return }
                            tip = (tip + 1) % tips.count
                        }
                    }
            }
        }.padding().background(.regularMaterial)
    }
}
