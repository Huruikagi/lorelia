import SwiftUI

struct LibraryView: View {
    @ObservedObject var book: Book
    let saves: Bool
    @State private var items: [LibraryItem]?
    @State private var error = false
    @State private var name = ""
    @State private var confirmation: LibraryAction?
    @State private var target = ""

    private var fallback: String {
        turnLabel(book.story?.turnCount ?? 0)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if saves {
                    Text(book.editor.title).font(.title2.bold())
                    Text("オートセーブとは別に、今の場面を残します。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        TextField("セーブ名（省略可）", text: $name).textFieldStyle(.roundedBorder)
                        Button("セーブ") {
                            book.changeLibrary(.save(name.trimmed.isEmpty ? fallback : name.trimmed))
                        }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent).disabled(name.count > 60)
                    }
                    if name.count > 60 { Text("60字以内で入力してください。").foregroundStyle(Color.warningText).font(.caption) }
                    Text("保存した場面").font(.headline).padding(.top, 8)
                } else {
                    Button { book.beginNewWorld() } label: {
                        Label("新しい世界を作る", systemImage: "plus").padding(.vertical, 6).frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                    Text("最初から遊ぶなら「設定をコピー」。途中から別の展開を試すなら「軌跡」の履歴で場面を開きます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if error {
                    Text("一覧を読み込めませんでした。")
                    Button("再読み込み") { Task { await reload() } }
                } else if let items {
                    if items.isEmpty { Text(saves ? "まだ手動セーブはありません。" : "最初の世界を作りましょう。").foregroundStyle(.secondary) }
                    ForEach(items, id: \.id) { item in
                        card(item)
                    }
                } else { ProgressView() }
            }.padding(20)
        }
        .background(Color.paper)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(saves ? "セーブとロード" : "世界一覧")
        .task { await reload() }
        .confirmationDialog(target, isPresented: Binding(
            get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            switch action {
            case .load:
                Button("この場面をロード", role: .destructive) { book.changeLibrary(action) }
            case .deleteSave:
                Button("手動セーブを削除", role: .destructive) { book.changeLibrary(action) }
            default: EmptyView()
            }
        }
    }

    private func reload() async {
        guard let local = book.local, let story = book.story else { return }
        error = false
        do { items = try await local.list(savesFor: saves ? story.worldId : nil) }
        catch { self.error = true }
    }

    private func card(_ item: LibraryItem) -> some View {
        let active = !saves && item.id == book.story?.worldId
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.started ? turnLabel(item.turns) : "本編開始前")
                if active { Text("現在の世界").bold().foregroundStyle(Color.pine) }
                Spacer()
                Text(Date(timeIntervalSince1970: TimeInterval(item.modified)), format: .dateTime.month().day().hour().minute())
            }.font(.caption).foregroundStyle(.secondary)
            Text(item.title).font(.title3.bold())
            if let turn = item.branchTurn {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = item.branchName, !name.isEmpty { Text(name).font(.subheadline.bold()) }
                        Text("\(turnLabel(turn))から分岐").font(.caption)
                    }
                } icon: { Image(systemName: "arrow.triangle.branch") }
                .foregroundStyle(Color.pine).padding(.vertical, 6).padding(.horizontal, 10)
                .background(Color.pine.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            }
            Label(item.player, systemImage: "person").font(.subheadline).lineLimit(2).foregroundStyle(Color.pine)
            Text(item.preview).lineLimit(2).font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                if saves {
                    Button("ロード") {
                        target = "「\(item.title)」に戻ります。今のオートセーブは上書きされます。残す場合は先に手動でセーブしてください。"
                        confirmation = .load(item.id)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        target = "手動セーブ「\(item.title)」を削除しますか？ 今の物語は残ります。"
                        confirmation = .deleteSave(item.id)
                    } label: { Image(systemName: "trash").frame(width: 44, height: 40) }
                    .accessibilityLabel("手動セーブを削除")
                } else {
                    Button("設定をコピー") { book.changeLibrary(.select(item.id, copy: true)) }
                    Spacer()
                    Button(active ? "戻る" : item.started ? "続きから" : "設定を開く") {
                        if active { book.panel = nil }
                        else { book.changeLibrary(.select(item.id, copy: false)) }
                    }.buttonStyle(.bordered)
                }
            }.font(.subheadline.bold())
        }.padding(16)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(active ? Color.pine : Color.clear, lineWidth: 1.5))
    }
}
