import SwiftUI

extension WikiPage {
    var excerpt: String {
        let body = sections.first { !$0.body.trimmed.isEmpty }?.body ?? ""
        return body.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
    }

    static func symbol(_ category: String) -> String {
        switch category {
        case "人物": return "person.2"
        case "場所": return "map"
        case "国家": return "flag"
        case "組織": return "building.columns"
        case "道具": return "shippingbox"
        case "魔法": return "sparkles"
        case "歴史・文化": return "scroll"
        default: return "bookmark"
        }
    }
}

struct PageSummary: View {
    let page: WikiPage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if page.category == "人物" { Portrait(parts: page.portraitParts, size: 44, photo: page.photo) }
                Text(page.title).font(.headline)
            }
            ForEach(page.sections.indices, id: \.self) { i in
                let section = page.sections[i]
                Text(section.heading).font(.subheadline.bold()).foregroundStyle(Color.pine)
                Text(section.body.isEmpty ? "未記入" : section.body).lineSpacing(5)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }
}

private struct PageDraft: Identifiable {
    let page: WikiPage
    var id: String { page.id }
}

struct WikiBrowser: View {
    @ObservedObject var book: Book
    var attributes = AttributeSource()
    var record: SceneRecord? = nil
    var recordTurn: UInt32? = nil
    private var memories: SharedHistory? {
        guard record == nil || recordTurn != nil else { return nil }
        return SharedHistory(local: book.local, story: book.story, turn: recordTurn, before: before, book: book)
    }
    @State private var before = false
    @Environment(\.dismiss) private var dismiss
    @State private var path = [WikiRoute]()
    @State private var edit: PageDraft?
    @State private var focus: PageDraft?
    @State private var remove: WikiPage?
    @State private var search = ""
    private var world: World {
        guard let record else { return book.editor }
        return before ? record.before : record.after
    }
    private var editable: Bool { record == nil }
    private var matches: [WikiPage] {
        let q = search.trimmed
        if q.isEmpty { return world.pages }
        return world.pages.filter { page in
            [page.category, page.title].contains { $0.localizedStandardContains(q) } ||
            page.sections.contains { $0.heading.localizedStandardContains(q) || $0.body.localizedStandardContains(q) }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            index
                .task(id: memories?.attributeKey) { await attributes.load(memories) }
                .navigationTitle(editable ? "設定集" : "この場面の記録")
                .searchable(text: $search, prompt: "ページ名・種類・本文を検索")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
                    if editable {
                        ToolbarItem(placement: .primaryAction) { newPage }
                    }
                }
                .wikiDestinations(world: world, memories: memories, path: $path) { page in
                    WikiArticle(world: world, page: page, memories: memories,
                                deepen: editable ? { focus = PageDraft(page: page) } : nil) { path.append(.article($0)) }
                        .toolbar {
                            if editable {
                                ToolbarItemGroup(placement: .primaryAction) {
                                    Button("編集") { edit = PageDraft(page: page) }
                                    Menu {
                                        if page.category == "人物" && book.screen != .settings && page.id != world.player {
                                            Button("この役を演じる", systemImage: "person.crop.circle") {
                                                book.editor.player = page.id
                                            }
                                        }
                                        Button("ページを削除", systemImage: "trash", role: .destructive) {
                                            remove = page
                                        }.disabled(page.id == world.player)
                                    } label: { Image(systemName: "ellipsis.circle") }
                                }
                            }
                        }
                }
        }
        .safeAreaInset(edge: .bottom) {
            if editable && (book.unsaved || !book.error.isEmpty) {
                VStack(alignment: .leading, spacing: 6) {
                    if !book.error.isEmpty { Text(book.error).font(.footnote).foregroundStyle(Color.warningText) }
                    if book.unsaved {
                        HStack {
                            Text(book.editor.complete ? "設定全体に未保存の変更があります" : "舞台設定に戻り、未入力の項目を確認してください。")
                                .font(.caption)
                            Spacer()
                            Button("端末に保存") { book.saveSettings() }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                                .disabled(!book.editor.complete || book.busy)
                        }
                    }
                }.padding().background(.regularMaterial)
            }
        }
        .disabled(book.busy)
        .sheet(item: $focus) { draft in
            ExpansionSheet(book: book, target: draft.page)
        }
        .sheet(item: $edit) { draft in
            WikiEditor(book: book, page: draft.page) { page in
                let isNew = world.page(page.id) == nil
                book.editor.replacePage(page)
                if isNew { path.append(.article(page.id)) }
            }
        }
        .confirmationDialog("「\(remove?.title ?? "")」を削除しますか？ 本文中のリンクは参照先のない状態で残ります。",
                            isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
                            titleVisibility: .visible, presenting: remove) { page in
            Button("削除", role: .destructive) {
                path.removeAll { $0 == .article(page.id) || $0 == .map(page.id) }
                book.editor.pages.removeAll { $0.id == page.id }
            }
        }
        .interactiveDismissDisabled(book.busy)
        .readingAppearance()
    }

    private var index: some View {
        let values = attributes.rows(memories)
        let global = values.filter { $0.pageId == nil && (editable || before || !$0.changed) }
        let groups = Dictionary(grouping: matches, by: \.category)
        let categories = groups.keys.sorted { a, b in
            if a == "人物" || b == "人物" { return a == "人物" && b != "人物" }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return List {
            if record != nil {
                Picker("記録の時点", selection: $before) {
                    Text("生成前").tag(true)
                    Text("反映後").tag(false)
                }.pickerStyle(.segmented).listRowBackground(Color.clear)
            }
            if search.isEmpty && (!world.timeline.at.isEmpty || !world.timeline.summary.isEmpty) {
                Section {
                    TimelineSummary(timeline: world.timeline)
                }
            }
            if attributes.hasError(memories) {
                Text("数値・状態を読み込めませんでした。").foregroundStyle(Color.warningText)
            }
            if !global.isEmpty && search.isEmpty {
                Section("世界全体") {
                    ForEach(global, id: \.id) { item in
                        AttributeRow(item: item)
                    }
                }
            }
            if let record, !before && search.isEmpty {
                if let results = attributes.schedules(memories)?.results, !results.isEmpty {
                    Section("定期処理の結果") {
                        ForEach(results.indices, id: \.self) { index in
                            Label(results[index], systemImage: "repeat").monospacedDigit()
                        }
                    }
                }
                if let roll = record.roll {
                    Section("ダイス判定") { DiceView(roll: roll, display: .detail) }
                }
                RecordChanges(record: record, attributes: values.filter(\.changed)) { path.append(.article($0)) }
                if let memories {
                    NavigationLink {
                        InventoryView(history: memories, world: world)
                    } label: { Label("このときの持ち物", systemImage: "bag") }
                }
            }
            if search.isEmpty, let schedules = attributes.schedules(memories) {
                ScheduleList(rows: schedules.upcoming.filter { $0.pageId == nil }, clock: world.timeline)
            }
            Section {
                Text(world.title).font(.title2.bold())
                Label("あなたの役　" + world.role, systemImage: "person.fill").foregroundStyle(Color.pine)
                if let person = world.people.first(where: { $0.id == world.player }) ?? world.people.first {
                    NavigationLink(value: WikiRoute.map(person.id)) {
                        Label("人物相関図", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
                if editable {
                    NavigationLink {
                        MobRoster(book: book)
                    } label: {
                        Label("モブアイコン", systemImage: "person.3")
                        Spacer()
                        Text("\(world.mobs.count)").foregroundStyle(.secondary)
                    }
                }
                if !editable {
                    DisclosureGroup("舞台と最初の状況") {
                        Text(world.setting)
                        Text(world.situation)
                    }
                    if !world.notes.isEmpty { DisclosureGroup("手書きメモ") { Text(world.notes) } }
                }
            }
            if categories.isEmpty { Text("一致するページはありません。").foregroundStyle(.secondary) }
            ForEach(categories, id: \.self) { category in
                Section {
                    ForEach(groups[category] ?? [], id: \.id) { page in
                        NavigationLink(value: WikiRoute.article(page.id)) {
                            if page.category == "人物" { Portrait(parts: page.portraitParts, size: 48, photo: page.photo) }
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(page.title).font(.headline)
                                    if page.id == world.player {
                                        Text("あなた").font(.caption.bold()).foregroundStyle(Color.pine)
                                    }
                                }
                                if !page.excerpt.isEmpty {
                                    Text(page.excerpt).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 5)
                        }
                    }
                } header: {
                    Label("\(category)　\(groups[category]?.count ?? 0)", systemImage: WikiPage.symbol(category))
                        .font(.subheadline.bold()).foregroundStyle(Color.pine)
                }
            }
        }.scrollContentBackground(.hidden).background(Color.paper)
    }

    private var newPage: some View {
        Menu {
            ForEach(wikiTemplates(), id: \.category) { template in
                Button(template.category, systemImage: WikiPage.symbol(template.category)) {
                    create(template.category, headings: template.headings)
                }
            }
            Divider()
            Button("自由なページ", systemImage: "square.and.pencil") { create("", headings: ["概要"]) }
        } label: { Image(systemName: "plus") }
            .accessibilityLabel("ページを追加").disabled(world.pages.count >= World.pageLimit)
    }

    private func create(_ category: String, headings: [String]) {
        edit = PageDraft(page: WikiPage(id: UUID().uuidString, title: "", category: category, shortName: "", avatar: [], photo: nil,
            sections: headings.map { WikiSection(heading: $0, body: "", links: []) }))
    }
}

struct WikiArticle: View {
    var attributes = AttributeSource()
    let world: World
    let page: WikiPage
    var memories: SharedHistory? = nil
    var deepen: (() -> Void)? = nil
    let visit: (String) -> Void
    @State private var showingPrompt = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Label(page.category, systemImage: WikiPage.symbol(page.category))
                        if world.player == page.id { Text("あなたの役") }
                        Spacer()
                        Menu("目次", systemImage: "list.bullet") {
                            ForEach(page.sections.indices, id: \.self) { i in
                                Button(page.sections[i].heading) { withAnimation { proxy.scrollTo(i, anchor: .top) } }
                            }
                        }
                    }.font(.subheadline.bold()).foregroundStyle(Color.pine)
                    HStack(spacing: 16) {
                        if page.category == "人物" { Portrait(parts: page.portraitParts, size: 92, photo: page.photo) }
                        Text(page.title).font(.largeTitle.bold())
                    }
                    if attributes.hasError(memories) {
                        Text("数値・状態を読み込めませんでした。").foregroundStyle(Color.warningText)
                    }
                    PageAttributes(rows: attributes.rows(memories).filter { $0.pageId == page.id },
                                   history: memories, clock: world.timeline)
                    if let schedules = attributes.schedules(memories) {
                        ScheduleList(rows: schedules.upcoming.filter { $0.pageId == page.id }, clock: world.timeline)
                    }
                    if page.category == "人物" {
                        NavigationLink(value: WikiRoute.map(page.id)) {
                            Label("この人の相関図", systemImage: "point.3.connected.trianglepath.dotted")
                        }.font(.subheadline.bold()).buttonStyle(.bordered)
                    }
                    if let deepen {
                        Button("このページを深掘りする", systemImage: "sparkles", action: deepen)
                            .buttonStyle(.bordered).font(.subheadline.bold())
                    }
                    if let memories, page.category == "人物", page.id != world.player {
                        SharedHistoryCard(history: memories, world: world, person: page)
                            .id([memories.story.revision, String(memories.through), world.player, page.id])
                        if let book = memories.book {
                            InterludeShelf(book: book, first: 0, through: memories.through, person: page.id)
                        }
                    }
                    if page.category == "人物" {
                        Button("画像生成用の文章をコピー", systemImage: "doc.on.doc") { showingPrompt = true }
                            .font(.callout)
                            .sheet(isPresented: $showingPrompt) { PortraitPromptSheet(page: page) }
                    }
                    ForEach(page.sections.indices, id: \.self) { i in
                        let section = page.sections[i]
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.heading).font(.headline).foregroundStyle(Color.pine)
                            if section.body.trimmed.isEmpty {
                                Text("未記入").foregroundStyle(.secondary)
                            } else {
                                Text(world.wikiText(section)).lineSpacing(7).fixedSize(horizontal: false, vertical: true)
                            }
                        }.id(i)
                    }
                    let sources = world.referring(to: page.id)
                    if !sources.isEmpty {
                        Divider()
                        Text("このページへのリンク").font(.headline)
                        ForEach(sources, id: \.id) { source in
                            Button { visit(source.id) } label: {
                                Label(source.title + "　·　" + source.category, systemImage: "arrow.turn.up.left")
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }
        }
        .background(Color.paper)
        .task(id: memories?.attributeKey) { await attributes.load(memories) }
        .navigationTitle("設定集").navigationBarTitleDisplayMode(.inline)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "lorelia", let target = world.page(url.lastPathComponent) else { return .discarded }
            visit(target.id)
            return .handled
        })
    }

}

extension World {
    func wikiText(_ section: WikiSection, body: String? = nil) -> AttributedString {
        var result = AttributedString()
        let parts = (body ?? section.body).components(separatedBy: "[[")
        result += AttributedString(parts[0])
        for part in parts.dropFirst() {
            guard let end = part.range(of: "]]"),
                  let link = section.links.first(where: { $0.label == String(part[..<end.lowerBound]) }) else {
                result += AttributedString("[[" + part)
                continue
            }
            var label = AttributedString(link.label)
            if page(link.target) != nil {
                label.link = URL(string: "lorelia://page/" + link.target)
                label.underlineStyle = .single
            } else {
                label += AttributedString("（参照先なし）")
                label.foregroundColor = Color.secondary
            }
            result += label
            result += AttributedString(String(part[end.upperBound...]))
        }
        return result
    }
}
