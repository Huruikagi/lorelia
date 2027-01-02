import SwiftUI

private struct SectionDraft: Identifiable {
    let id = UUID()
    var value: WikiSection
}

struct WikiEditor: View {
    @ObservedObject var book: Book
    let original: WikiPage
    let apply: (WikiPage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var category: String
    @State private var shortName: String
    @State private var avatar: [UInt32]
    @State private var editingAvatar = false
    @State private var addingRelation = false
    @State private var importingPhoto = false
    @State private var photo: String?
    @State private var cropData: Data?
    @State private var fields: [SectionDraft]
    @State private var request = ""
    @State private var discard = false

    init(book: Book, page: WikiPage, apply: @escaping (WikiPage) -> Void) {
        self.book = book
        original = page
        self.apply = apply
        _title = State(initialValue: page.title)
        _category = State(initialValue: page.category)
        _shortName = State(initialValue: page.shortName)
        _avatar = State(initialValue: page.avatar)
        _photo = State(initialValue: page.photo)
        _fields = State(initialValue: page.sections.map { SectionDraft(value: $0) })
    }

    private var page: WikiPage {
        WikiPage(id: original.id, title: title.trimmed, category: category.trimmed,
                 shortName: category.trimmed == "人物" ? shortName.trimmed : "",
                 avatar: category.trimmed == "人物" ? avatar : [],
                 photo: category.trimmed == "人物" ? photo : nil, sections: fields.map(\.value))
    }

    private var ready: Bool { validPage(page: page) }
    private var changed: Bool { page != original || !request.isEmpty || book.pageProposal != nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let suggestion = book.pageProposal {
                    preview(suggestion)
                } else { form.disabled(book.busy) }
                if !book.error.isEmpty {
                    Text(book.error).font(.footnote).foregroundStyle(Color.warningText).padding(10)
                }
                if book.busy { GenerationProgress(book: book) }
            }
            .navigationTitle(book.pageProposal == nil ? "ページを編集" : "AIの修正案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        if changed { discard = true } else { dismiss() }
                    }.disabled(book.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("反映") {
                        if let id = page.photo, let cropData { book.draftPhotos[id] = cropData }
                        apply(page)
                        dismiss()
                    }
                        .disabled(!ready || book.busy || book.pageProposal != nil)
                }
            }
            .confirmationDialog("このページの編集を破棄しますか？", isPresented: $discard, titleVisibility: .visible) {
                Button("破棄する", role: .destructive) { dismiss() }
            }
        }
        .sheet(isPresented: $addingRelation) {
            RelationEditor(people: book.editor.people, source: page) { target, arrow, label in
                if let i = fields.firstIndex(where: { $0.value.heading == "人間関係" }) {
                    fields[i].value.addRelation(to: target, arrow: arrow, label: label)
                } else {
                    var section = WikiSection(heading: "人間関係", body: "", links: [])
                    section.addRelation(to: target, arrow: arrow, label: label)
                    fields.append(SectionDraft(value: section))
                }
            }
        }
        .sheet(isPresented: $editingAvatar) {
            AvatarEditor(parts: page.portraitParts) {
                avatar = $0
                photo = nil
                cropData = nil
            }
        }
        .sheet(isPresented: $importingPhoto) {
            PortraitImport { data in
                photo = UUID().uuidString
                cropData = data
            }
        }
        .interactiveDismissDisabled(changed || book.busy)
        .onDisappear { book.pageProposal = nil }
        .readingAppearance()
    }

    private var form: some View {
        Form {
            Section {
                if category.trimmed == "人物" {
                    HStack(spacing: 14) {
                        Portrait(parts: page.portraitParts, size: 72, photo: photo, preview: cropData)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("人物アイコン").font(.headline)
                            Text(photo == nil ? "パーツ・モブ" : "取り込んだ画像")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button(photo == nil ? "画像から作成" : "別の画像から作成", systemImage: "photo") {
                        importingPhoto = true
                    }
                    Button(photo == nil ? "アイコンを編集" : "パーツ・モブから選ぶ", systemImage: "person.crop.circle") {
                        editingAvatar = true
                    }
                    if photo != nil {
                        Button("取り込んだ画像を外す", role: .destructive) {
                            photo = nil
                            cropData = nil
                        }
                    }
                }
                TextField("ページ名", text: $title)
                if category.trimmed == "人物" {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("短縮名") {
                            TextField("空欄ならページ名を表示", text: $shortName)
                                .multilineTextAlignment(.trailing)
                        }
                        if page.shortName.unicodeScalars.count > 80 {
                            Text("短縮名は80文字以内で入力してください。")
                                .font(.footnote).foregroundStyle(Color.warningText)
                        } else {
                            Text("アイコンの下だけに使います。目安は2〜4文字です。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    TextField("種類を入力（例　暦）", text: $category)
                    Menu("選ぶ") {
                        ForEach(categories, id: \.self) { value in Button(value) { category = value } }
                    }
                }.disabled(page.id == book.editor.player)
            } header: { Text("基本情報") }
              footer: {
                Text("ページ名は角括弧を除く80字、種類は32字まで。反映した変更は設定集からまとめて端末に保存できます。")
            }
            ForEach($fields) { $item in
                Section {
                    SectionEditor(section: $item.value, pages: book.editor.pages.filter { $0.id != original.id })
                    if fields.count > 1 {
                        Button("この見出しを削除", role: .destructive) {
                            let id = item.id
                            fields.removeAll { $0.id == id }
                        }.font(.footnote)
                    }
                }
            }
            Section {
                if page.category == "人物" && book.editor.people.contains(where: { $0.id != page.id }) {
                    Button("相関図に関係を追加", systemImage: "person.2.badge.plus") {
                        addingRelation = true
                    }.disabled(fields.count >= 64 && !fields.contains { $0.value.heading == "人間関係" })
                }
                Button("見出しを追加", systemImage: "plus") {
                    fields.append(SectionDraft(value: WikiSection(heading: "", body: "", links: [])))
                }.disabled(fields.count >= 64)
                if !ready {
                    Text("ページ名、種類、各見出しを入力してください。本文は空欄でも保存できます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                GenerationControls(book: book)
                TextField("例　衛兵時代のエピソードを加えて", text: $request, axis: .vertical)
                    .lineLimit(2...6)
                Button("修正案をもらう", systemImage: "sparkles") { book.revisePage(page, instruction: request) }
                    .disabled(!ready || !book.canGenerate || !book.editor.complete || request.trimmed.isEmpty || request.count > 2000)
                if !book.editor.complete { Text("先に舞台設定の入力を確認してください。").font(.footnote) }
            } header: { Text("このページをAIと練る") }
              footer: { Text("設定集と編集中のページを送信します。希望は2,000字まで。修正案は採用するまで反映されません。") }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden).background(Color.paper)
    }

    private var categories: [String] {
        Set(wikiTemplates().map(\.category) + book.editor.pages.map(\.category)).sorted()
    }

    private func preview(_ suggestion: WikiPage) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                PageSummary(page: suggestion)
                Button("案を取り込んで編集する") {
                    title = suggestion.title
                    fields = suggestion.sections.map { SectionDraft(value: $0) }
                    request = ""
                    book.pageProposal = nil
                }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                Button("採用せず編集に戻る") { book.pageProposal = nil }
            }.padding(20)
        }
    }
}

extension WikiSection {
    mutating func connect(label: String, to page: WikiPage) {
        let token = "[[" + label + "]]"
        if !body.contains(token) {
            // Only wrap prose. Earlier links and their labels stay intact.
            var start = body.startIndex
            var inserted = false
            while start < body.endIndex {
                let next = body.range(of: "[[", range: start..<body.endIndex)
                if let range = body.range(of: label, range: start..<(next?.lowerBound ?? body.endIndex)) {
                    body.replaceSubrange(range, with: token)
                    inserted = true
                    break
                }
                guard let next, let close = body.range(of: "]]", range: next.upperBound..<body.endIndex) else { break }
                start = close.upperBound
            }
            if !inserted { body += token }
        }
        links.removeAll { $0.label == label }
        links.append(WikiLink(label: label, target: page.id))
    }

    mutating func unlink(_ label: String) {
        body = body.replacingOccurrences(of: "[[" + label + "]]", with: label)
        links.removeAll { $0.label == label }
    }
}

private struct SectionEditor: View {
    @Binding var section: WikiSection
    let pages: [WikiPage]
    @State private var label = ""
    @State private var choosing = false
    @State private var retarget = false

    var body: some View {
        TextField("見出し", text: $section.heading).font(.headline).foregroundStyle(Color.pine)
        TextField("本文（任意）", text: $section.body, axis: .vertical).lineLimit(2...12).lineSpacing(5)
        if section.heading.unicodeScalars.count > 80 || section.body.unicodeScalars.count > 8000 {
            Text("見出しは80字、本文は8,000字までです。").font(.footnote).foregroundStyle(Color.warningText)
        }
        ForEach(wikiLabels(body: section.body), id: \.self) { value in
            HStack {
                Button { label = value; retarget = true; choosing = true } label: {
                    Label(value + " → " + destination(value), systemImage: "link").font(.subheadline)
                }
                Spacer()
                Button("解除") { section.unlink(value) }.font(.subheadline)
            }.buttonStyle(.borderless)
        }
        Button("リンクを追加", systemImage: "link.badge.plus") {
            label = ""
            retarget = false
            choosing = true
        }.disabled(pages.isEmpty)
        .sheet(isPresented: $choosing) {
            LinkPicker(pages: pages, initial: label, retarget: retarget) { text, target in
                section.connect(label: text, to: target)
            }.readingAppearance()
        }
    }

    private func destination(_ value: String) -> String {
        if let link = section.links.first(where: { $0.label == value }), !link.target.isEmpty {
            return pages.first(where: { $0.id == link.target })?.title ?? "参照先なし"
        }
        let same = pages.filter { $0.title == value }
        return same.count == 1 ? same[0].title : "リンク先を選択"
    }
}

private struct LinkPicker: View {
    let pages: [WikiPage]
    let initial: String
    let retarget: Bool
    let choose: (String, WikiPage) -> Void
    @State private var label = ""
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if retarget { Text(initial) }
                    else { TextField("表示する言葉（省略時はページ名）", text: $label) }
                } footer: {
                    Text("本文に [[表示する言葉]] を挿入します。同じ見出し内の同じ表示名はすべて同じページを参照します。")
                }
                ForEach(pages.filter { search.isEmpty || ($0.category + $0.title).localizedStandardContains(search) }, id: \.id) { page in
                    Button {
                        choose(retarget ? initial : label.trimmed.isEmpty ? page.title : label.trimmed, page)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(page.title).font(.headline)
                            Text(page.category + "　·　" + String(page.id.prefix(6))).font(.caption)
                            Text(page.excerpt).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.disabled(label.contains("[") || label.contains("]") || label.unicodeScalars.count > 80)
                }
            }
            .searchable(text: $search, prompt: "リンク先を検索")
            .navigationTitle("リンク先を選択").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
            }
        }
    }
}
