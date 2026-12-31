import SwiftUI

struct WorldStudio: View {
    @ObservedObject var book: Book
    @FocusState private var typing: Bool
    private let seeds = [
        ("moon.stars", "北門の夜", "私は北門の見習い番兵。今月は日没に閉門し、来月から常時開放。月末の日没直後、親しい行商人が今だけ開けてくれと頼みに来る。"),
        ("tram", "夜空を渡る列車", "星を結ぶ夜行列車で働く新人車掌。今夜、時刻表にない駅から、私宛の古い切符を持った客が乗ってくる。"),
        ("water.waves", "海辺の古書店", "海辺の町で祖母の古書店を継いだ私。雨が降る日だけ、まだ誰も書いていない未来の日記が棚に並ぶ。")
    ]

    @ViewBuilder var body: some View {
        if let proposal = book.proposal {
            Text("AIからの修正案").font(.title.bold())
            Text("採用すると編集中の設定がこの内容に置き換わります。").font(.callout).foregroundStyle(.secondary)
            WorldSummary(world: proposal)
            primary("この案を採用して保存", icon: "checkmark") { book.saveSettings() }
            Button("採用せず編集に戻る") { book.proposal = nil }.frame(maxWidth: .infinity)
        } else if book.creating {
            seedForm
        } else {
            editor
        }
    }

    @ViewBuilder private var seedForm: some View {
        NightSky()
        Text("どんな世界で遊ぶ？").font(.title.bold())
        TextField("例　空に浮かぶ街で、最後の郵便配達人を演じたい", text: $book.idea, axis: .vertical)
            .lineLimit(3...7).focused($typing).padding(14).background(.white, in: RoundedRectangle(cornerRadius: 14))
        if book.idea.count > 2000 { lengthWarning }
        VStack(alignment: .leading, spacing: 12) {
            Text("一言のヒント").font(.subheadline.bold()).foregroundStyle(.secondary)
            ForEach(seeds.indices, id: \.self) { index in
                let seed = seeds[index]
                Button { typing = false; book.idea = seed.2 } label: {
                    HStack {
                        Label(seed.1, systemImage: seed.0)
                        Spacer()
                        Image(systemName: "arrow.up.left").font(.caption)
                    }.frame(minHeight: 32).contentShape(Rectangle())
                }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            Text("設定の作り込み").font(.headline)
            Picker("設定の作り込み", selection: $book.detail) {
                Text("手軽に").tag(Detail.quick)
                Text("じっくり").tag(Detail.rich)
                Text("とことん").tag(Detail.deep)
            }.pickerStyle(.segmented)
            Text(detailHint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        GenerationControls(book: book)
        primary("世界を作る", icon: "sparkles") { book.plan() }
            .disabled(!book.canGenerate || book.idea.trimmed.isEmpty || book.idea.count > 2000)
        Text("まず設定案を作ります。内容を確認し、好きなところを直してから本編を始められます。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var detailHint: String {
        switch book.detail {
        case .quick: return "舞台と少人数の登場人物を短くまとめ、すぐ遊べる設定に。"
        case .rich: return "街の習慣や人物の背景、関係性を掘り下げます。"
        case .deep: return "歴史、勢力、人物の因縁まで。生成時間と利用量が増えることがあります。"
        }
    }

    @ViewBuilder private var editor: some View {
        Text(book.screen == .settings ? "舞台設定" : "舞台を整える").font(.title.bold())
        Text(book.screen == .settings ? "ここでは物語は進みません。保存した設定が、次の応答から反映されます。" : "ここではまだ物語は進みません。登場人物と役を入れ替えてから始めることもできます。")
            .font(.callout).foregroundStyle(.secondary)
        field("題名", $book.editor.title, limit: 60)
        field("舞台とルール", $book.editor.setting)
        field("あなたの役", $book.editor.player)
        if book.screen != .settings {
            Menu {
                ForEach(book.editor.people.indices, id: \.self) { index in
                    Button(String(book.editor.people[index].prefix(38))) {
                        typing = false
                        book.editor.exchangeRole(at: index)
                    }
                }
            } label: {
                Label("登場人物と役を入れ替える", systemImage: "arrow.left.arrow.right")
            }.disabled(book.editor.people.isEmpty || book.editor.player.trimmed.isEmpty)
            Text("登場人物欄の1行を「あなたの役」と交換します。必要に応じて関係や最初の状況も直してください。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        field("登場人物", $book.editor.cast)
        field("最初の状況", $book.editor.situation)
        if book.unsaved {
            Button("編集を端末に保存") { typing = false; book.saveSettings() }
                .buttonStyle(.bordered).disabled(!book.editor.complete)
        } else {
            Label("設定を端末に保存済み", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(Color.pine)
        }
        Divider()
        GenerationControls(book: book)
        VStack(alignment: .leading, spacing: 10) {
            Text("AIと設定を練る").font(.headline)
            TextField("例　ふたりを昔の幼なじみにして", text: $book.request, axis: .vertical)
                .lineLimit(2...5).focused($typing).padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12))
            if book.request.count > 2000 { lengthWarning }
            Button("修正案をもらう") { typing = false; book.plan() }
                .buttonStyle(.bordered)
                .disabled(!book.canGenerate || !book.editor.complete || book.request.trimmed.isEmpty || book.request.count > 2000)
        }
        if book.screen == .settings {
            primary(book.unsaved ? "設定を保存して本編へ" : "本編へ戻る", icon: "book") {
                if book.unsaved { book.saveSettings(returnToStory: true) }
                else { book.closeStudio() }
            }.disabled(!book.editor.complete)
        } else {
            primary("本編を始める", icon: "book") { book.play() }
                .disabled(!book.canGenerate || !book.editor.complete)
            Text("表示中の設定を保存し、最初の場面を生成します。修正の希望欄は本編に送りません。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var lengthWarning: some View {
        Text("2,000字以内で入力してください。").font(.caption).foregroundStyle(.red)
    }

    private func field(_ label: String, _ text: Binding<String>, limit: Int = 2000) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.subheadline.bold()).foregroundStyle(Color.pine)
            TextField(label, text: text, axis: .vertical)
                .lineLimit(1...10).lineSpacing(5).focused($typing)
                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12))
            if text.wrappedValue.trimmed.isEmpty || text.wrappedValue.unicodeScalars.count > limit {
                Text("1〜\(limit)字で入力してください。").font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button { typing = false; action() } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity).padding(.vertical, 8)
        }.buttonStyle(.borderedProminent)
    }
}

struct WorldSummary: View {
    let world: World
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(world.title).font(.title2.bold())
            section("舞台とルール", world.setting)
            section("あなたの役", world.player)
            section("登場人物", world.cast)
            section("最初の状況", world.situation)
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }

    private func section(_ name: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.subheadline.bold()).foregroundStyle(Color.pine)
            Text(text).lineSpacing(5)
        }
    }
}

extension World {
    var people: [String] {
        cast.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty }
    }

    mutating func exchangeRole(at index: Int) {
        var others = people
        guard others.indices.contains(index) else { return }
        swap(&player, &others[index])
        cast = others.joined(separator: "\n")
    }
}
