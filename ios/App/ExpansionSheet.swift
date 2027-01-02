import SwiftUI

struct ExpansionSheet: View {
    @ObservedObject var book: Book
    @Environment(\.dismiss) private var dismiss
    @State private var deep: Bool
    @State private var target: WikiPage?
    @State private var review: ExpansionReview?
    @State private var choosing = false
    @State private var path = [WikiRoute]()
    private let direct: Bool

    init(book: Book, target: WikiPage? = nil, review: ExpansionReview? = nil) {
        self.book = book
        direct = target != nil
        _deep = State(initialValue: target != nil)
        _target = State(initialValue: target)
        _review = State(initialValue: review)
    }

    private var mode: ExpansionMode {
        guard deep else { return .broaden }
        if let target { return .focus(id: target.id) }
        return .deepen
    }

    private var remaining: Int { World.pageLimit - book.editor.pages.count }

    private var estimate: String {
        switch remaining {
        case 1: return "残り1ページ分の提案を作ります。"
        case 2: return "新規ページは2件までです。"
        default: return "新規ページは2〜\(min(remaining, 6))件が目安です。"
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let review {
                        ExpansionPreview(review: review)
                            .environment(\.openURL, OpenURLAction { url in
                                guard url.scheme == "lorelia", url.host == "page",
                                      let page = review.proposal.world.page(url.lastPathComponent) else { return .discarded }
                                path.append(.article(page.id))
                                return .handled
                            })
                    } else {
                        options.disabled(book.busy)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .id(review != nil)
            .background(Color.paper)
            .navigationTitle(review != nil ? "追加案の確認" : direct ? "このページを深掘り" : "もっと世界を広げる")
            .navigationBarTitleDisplayMode(.inline)
            .wikiDestinations(world: review?.proposal.world ?? .blank, memories: nil, path: $path) { page in
                if let world = review?.proposal.world {
                    WikiArticle(world: world, page: page) { path.append(.article($0)) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(review == nil ? "閉じる" : "採用せず戻る") {
                        if review == nil { dismiss() }
                        else { review = nil; book.error = "" }
                    }.disabled(book.busy)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if !book.error.isEmpty {
                        Text(book.error).font(.footnote).foregroundStyle(Color.warningText)
                    }
                    if book.busy {
                        GenerationProgress(book: book)
                    } else if let review {
                        action("設定集に反映", icon: "checkmark") {
                            do {
                                try review.adopt(into: book)
                                dismiss()
                            } catch { book.error = error.localizedDescription }
                        }
                    } else if remaining > 0 && book.editor.complete {
                        action("追加案をもらう", icon: "sparkles") {
                            book.expand(mode) { review = $0 }
                        }.disabled(!book.canGenerate)
                    }
                }.padding(.horizontal, 20).padding(.vertical, 12).background(.regularMaterial)
            }
        }
        .sheet(isPresented: $choosing) {
            ExpansionPicker(world: book.editor, selected: $target)
        }
        .interactiveDismissDisabled(book.busy || review != nil)
        // The underlying editor locks while generating. Keep Stop available here.
        .environment(\.isEnabled, true)
        .readingAppearance()
    }

    @ViewBuilder private var options: some View {
        if remaining <= 0 {
            ContentUnavailableView("設定集がいっぱいです", systemImage: "books.vertical",
                                   description: Text("上限は\(World.pageLimit)ページです。追加するには空きを作ってください。"))
        } else if !book.editor.complete {
            Text("舞台設定の未入力の項目を確認してから、もう一度開いてください。")
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if !direct {
                    Picker("広げ方", selection: $deep) {
                        Text("広げる").tag(false)
                        Text("深掘りする").tag(true)
                    }.pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Label(deep ? "ひとつのページを詳しく" : "新しい出会いや行き先を探す",
                          systemImage: deep ? "text.magnifyingglass" : "map")
                        .font(.headline).foregroundStyle(Color.pine)
                    Text(deep ? "人物の来歴や場所の習慣など、中心のページにまつわる設定を増やします。"
                              : "今の世界をもとに、どこに何を増やすかはAIにおまかせします。")
                        .lineSpacing(4)
                    if deep {
                        Divider()
                        if direct, let target {
                            PageChoice(page: target)
                        } else {
                            Button { choosing = true } label: {
                                HStack {
                                    if let target { PageChoice(page: target) }
                                    else { Label("中心のページもAIにおまかせ", systemImage: "sparkles") }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote)
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 18))
                Text(estimate + "必要に応じて既存ページへの追記も提案します。")
                Label("内容を確認してから反映できます。ターンも作中の時間も進みません。", systemImage: "clock")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("編集中の設定集と直近の本編の抜粋をOpenAIに送り、ChatGPTの利用枠を使います。")
                    .font(.footnote).foregroundStyle(.secondary)
                GenerationControls(book: book)
            }
        }
    }

    private func action(_ title: String, icon: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity).padding(.vertical, 8)
        }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
    }
}

private struct PageChoice: View {
    let page: WikiPage

    var body: some View {
        HStack(spacing: 12) {
            if page.category == "人物" { Portrait(parts: page.portraitParts, size: 42, photo: page.photo) }
            VStack(alignment: .leading, spacing: 4) {
                Text(page.category).font(.caption).foregroundStyle(.secondary)
                Text(page.title).font(.headline)
                if !page.excerpt.isEmpty {
                    Text(page.excerpt).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }.multilineTextAlignment(.leading)
    }
}

struct ExpansionPicker: View {
    let world: World
    @Binding var selected: WikiPage?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                Button { selected = nil; dismiss() } label: {
                    HStack {
                        Label("AIにおまかせ", systemImage: "sparkles")
                        Spacer()
                        if selected == nil { Image(systemName: "checkmark") }
                    }
                }
                ForEach(world.pages.filter { query.trimmed.isEmpty || $0.title.localizedStandardContains(query.trimmed)
                    || $0.category.localizedStandardContains(query.trimmed) }, id: \.id) { page in
                    Button {
                        selected = page
                        dismiss()
                    } label: {
                        HStack {
                            PageChoice(page: page)
                            Spacer()
                            if page.id == selected?.id { Image(systemName: "checkmark") }
                        }
                    }.foregroundStyle(.primary)
                }
            }
            .searchable(text: $query, prompt: "ページ名・種類を検索")
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("中心のページ").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
            }
        }.readingAppearance()
    }
}

private struct ExpansionPreview: View {
    let review: ExpansionReview
    private var additions: [PageAddition] { review.proposal.additions }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let focus = review.focus {
                Text("「\(focus.title)」を深掘り").font(.headline).foregroundStyle(Color.pine)
            }
            Text("新規 \(review.newPages.count)ページ　追記 \(additions.count)件").font(.title3.bold())
            Text("ページを開いて全文を確認できます。反映後は設定集で編集し、端末に保存してください。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 12) {
            Label("新規ページ", systemImage: "plus.square.on.square").font(.headline).foregroundStyle(Color.pine)
            ForEach(review.newPages, id: \.id) { page in
                NavigationLink(value: WikiRoute.article(page.id)) {
                    HStack {
                        PageChoice(page: page)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote)
                    }.padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
            }
        }
        if !additions.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("既存ページへの追記", systemImage: "text.append").font(.headline).foregroundStyle(Color.pine)
                ForEach(additions.indices, id: \.self) { i in
                    let addition = additions[i]
                    if let page = review.source.world.page(addition.id),
                       let section = review.proposal.world.page(addition.id)?.sections.first(where: { $0.heading.trimmed == addition.heading }) {
                        VStack(alignment: .leading, spacing: 10) {
                            NavigationLink(value: WikiRoute.article(page.id)) {
                                HStack {
                                    Text(page.title).font(.headline)
                                    Text(page.category).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote)
                                }
                            }
                            let existing = page.sections.first { $0.heading.trimmed == addition.heading }
                            Text(addition.heading + (existing == nil ? "（見出しを追加）" : "（末尾に追記）"))
                                .font(.subheadline.bold())
                            if let existing, !existing.body.isEmpty {
                                DisclosureGroup("現在の本文") {
                                    Text(review.source.world.wikiText(existing)).lineSpacing(4)
                                }
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Text(review.proposal.world.wikiText(section, body: addition.body))
                                .lineSpacing(5).textSelection(.enabled)
                        }.padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
        }
    }
}
