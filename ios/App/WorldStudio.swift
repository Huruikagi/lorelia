import SwiftUI

struct WorldStudio: View {
    @ObservedObject var book: Book
    @FocusState private var typing: Bool
    @State private var wiki = false
    @State private var expanding = false
    @State private var editingTime = false
    private let seeds = [
        ("moon.stars", "北門の夜", "私は北門の見習い番兵。今月は日没に閉門し、来月から常時開放。月末の日没直後、親しい行商人が今だけ開けてくれと頼みに来る。"),
        ("tram", "夜空を渡る列車", "星を結ぶ夜行列車で働く新人車掌。今夜、時刻表にない駅から、私宛の古い切符を持った客が乗ってくる。"),
        ("water.waves", "海辺の古書店", "海辺の町で祖母の古書店を継いだ私。雨が降る日だけ、まだ誰も書いていない未来の日記が棚に並ぶ。")
    ]

    @ViewBuilder var body: some View {
        if let proposal = book.proposal {
            Text("AIからの修正案").font(.title.bold())
            Text("採用すると、表示中の設定集を保存します。ページ名をタップして内容を確認できます。").font(.callout).foregroundStyle(.secondary)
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
            .lineLimit(3...7).focused($typing).padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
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
        VStack(alignment: .leading, spacing: 10) {
            Text("年号").font(.headline)
            Picker("年号", selection: $book.eraMode) {
                Text("指定に従う").tag(EraMode.automatic)
                Text("なし").tag(EraMode.plain)
                Text("あり").tag(EraMode.named)
            }.pickerStyle(.segmented)
            Text(book.eraMode == .named ? "年号の指定がなければ、AIが舞台に合った名前を考えます。"
                 : book.eraMode == .plain ? "年号を付けず、年を数字で表示します。"
                 : "「星航暦318年」のように入力すると、その年号を使います。指定がなければ年号は付きません。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        WorldNotificationOption()
        GenerationControls(book: book)
        primary("世界を作る", icon: "sparkles") { typing = false; book.plan() }
            .disabled(!book.canGenerate || book.idea.trimmed.isEmpty || book.idea.count > 2000)
        Text("まず設定案を作ります。内容を確認し、好きなところを直してから本編を始められます。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var detailHint: String {
        switch book.detail {
        case .quick: return "2〜3ページを目安に、少人数と舞台を短くまとめます。"
        case .rich: return "4〜7ページを目安に、街の習慣や人物の背景、関係性を掘り下げます。"
        case .deep: return "8〜12ページを目安に、歴史、勢力、人物の因縁まで。生成時間と利用量が増えることがあります。"
        }
    }

    @ViewBuilder private var editor: some View {
        Text(book.screen == .settings ? "舞台設定" : "舞台を整える").font(.title.bold())
        Text(book.screen == .settings ? "ここでは物語は進みません。保存した設定が、次の応答から反映されます。" : "ここではまだ物語は進みません。登場人物と役を入れ替えてから始めることもできます。")
            .font(.callout).foregroundStyle(.secondary)
        field("題名", $book.editor.title, limit: 60)
        Button { typing = false; wiki = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("設定集を開く", systemImage: "books.vertical").font(.headline)
                    Spacer()
                    Text("\(book.editor.pages.count)ページ").font(.subheadline)
                    Image(systemName: "chevron.right")
                }
                Text(book.editor.pages.prefix(5).map(\.title).joined(separator: "  ·  "))
                    .lineLimit(2).foregroundStyle(.white.opacity(0.85)).font(.callout)
                Divider().overlay(.white.opacity(0.35))
                HStack {
                    if let role = book.editor.page(book.editor.player) {
                        Portrait(parts: role.portraitParts, size: 40, photo: role.photo)
                    }
                    Text("あなたの役　" + book.editor.role).font(.subheadline.bold())
                }
            }.multilineTextAlignment(.leading).foregroundStyle(.white).padding(18)
                .background(Color.cover, in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
            .sheet(isPresented: $wiki) { WikiBrowser(book: book) }
        Button {
            typing = false
            expanding = true
        } label: {
            HStack {
                Label("もっと世界を広げる", systemImage: "sparkles")
                Spacer()
                Image(systemName: "chevron.right").font(.footnote)
            }.font(.subheadline.bold()).padding(16)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
        }
        .sheet(isPresented: $expanding) { ExpansionSheet(book: book) }
        if book.screen != .settings {
            Picker("あなたの役", selection: $book.editor.player) {
                ForEach(book.editor.people, id: \.id) { page in
                    Text(page.title).tag(page.id)
                }
            }.pickerStyle(.menu).disabled(book.editor.people.count < 2)
            Text("役を変えるときは、最初の状況や関係も確認してください。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        field("舞台とルール", $book.editor.setting, limit: 8000)
        field("最初の状況", $book.editor.situation, limit: 4000)
        VStack(alignment: .leading, spacing: 14) {
            TimelineSummary(timeline: book.editor.timeline)
            Button("作中日時とルールを編集", systemImage: "calendar") {
                typing = false
                editingTime = true
            }
        }.padding(16).background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
            .sheet(isPresented: $editingTime) { TimelineEditor(timeline: $book.editor.timeline) }
        if book.screen == .settings {
            Text("手書きメモ").font(.headline)
            TextField("現在地、同行者、まだ果たしていない約束など", text: $book.editor.notes, axis: .vertical)
                .lineLimit(3...10).focused($typing).padding(12)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
            Text("AIの自動更新では変更されません。保存すると次の応答に使われます。4,000字まで。")
                .font(.footnote).foregroundStyle(book.editor.notes.unicodeScalars.count > 4000 ? Color.warningText : Color.secondary)
        }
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
                .lineLimit(2...5).focused($typing).padding(12).background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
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
            Text("表示中の設定を保存し、最初の場面を生成します。本編では作中日時と設定集をAIが自動で更新します。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var lengthWarning: some View {
        Text("2,000字以内で入力してください。").font(.caption).foregroundStyle(Color.warningText)
    }

    private func field(_ label: String, _ text: Binding<String>, limit: Int = 2000) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.subheadline.bold()).foregroundStyle(Color.pine)
            TextField(label, text: text, axis: .vertical)
                .lineLimit(1...10).lineSpacing(5).focused($typing)
                .padding(12).background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
            if text.wrappedValue.trimmed.isEmpty || text.wrappedValue.unicodeScalars.count > limit {
                Text("1〜\(limit)字で入力してください。").font(.caption).foregroundStyle(Color.warningText)
            }
        }
    }

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button { typing = false; action() } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity).padding(.vertical, 8)
        }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
    }
}

struct WorldSummary: View {
    let world: World
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(world.title).font(.title2.bold())
            section("舞台とルール", world.setting)
            section("あなたの役", world.role)
            section("最初の状況", world.situation)
            TimelineSummary(timeline: world.timeline)
            if !world.notes.isEmpty { section("手書きメモ", world.notes) }
            ForEach(world.pages, id: \.id) { page in
                DisclosureGroup(page.category + "　" + page.title) {
                    PageSummary(page: page)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ name: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.subheadline.bold()).foregroundStyle(Color.pine)
            Text(text).lineSpacing(5)
        }
    }
}
