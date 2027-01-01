import SwiftUI

struct CurrentSituation: View {
    let clock: Timeline
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(clock.date(clock.at), systemImage: "clock")
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if !clock.summary.trimmed.isEmpty {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 4) {
                            Text("今の状況")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        }
                    }.fixedSize().accessibilityValue(expanded ? "展開中" : "折りたたみ")
                }
            }.font(.footnote)
            if expanded && !clock.summary.trimmed.isEmpty {
                Text(clock.summary).font(.callout).lineSpacing(5).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }
}

struct RecapSheet: View {
    @ObservedObject var book: Book
    let local: LocalStory
    let story: StorySnapshot
    @Environment(\.dismiss) private var dismiss
    @State private var scenes: [HistoryScene] = []
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                if failed {
                    Text("あらすじを読み込めませんでした。")
                } else if scenes.isEmpty {
                    ProgressView()
                }
                ForEach(scenes, id: \.turn) { scene in
                    NavigationLink(value: scene.turn) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(turnLabel(scene.turn)).font(.caption.bold()).foregroundStyle(Color.pine)
                            Text(scene.recap).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                        }.padding(.vertical, 6)
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("前回のあらすじ")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .navigationDestination(for: UInt32.self) { turn in
                SceneReader(book: book, local: local, story: story, turn: turn)
            }
            .task {
                do { scenes = try await local.recentScenes(story) }
                catch { failed = true }
            }
        }.readingAppearance()
    }
}

struct TranscriptLinks {
    var revision: String?
    var lines: [Int: AttributedString] = [:]
    var casts: [Int: SceneCast] = [:]

    static func url(turn: UInt32, id: String) -> URL? {
        URL(string: "lorelia://scene/\(turn)/\(id)")
    }

    // Reserve every occurrence of longer names, even when ambiguous or already linked.
    static func annotate(_ text: String, pages: [WikiPage], turn: UInt32) -> AttributedString {
        let groups = Dictionary(grouping: pages, by: \.title)
        var reserved = IndexSet()
        var matches: [(Range<String.Index>, String)] = []
        for name in groups.keys.sorted(by: { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }) {
            guard !name.isEmpty, let group = groups[name] else { continue }
            var linked = false
            var start = text.startIndex
            while let range = text.range(of: name, options: .literal, range: start..<text.endIndex) {
                start = range.upperBound
                let span = NSRange(range, in: text)
                let offsets = span.location..<NSMaxRange(span)
                if reserved.intersects(integersIn: offsets) { continue }
                reserved.insert(integersIn: offsets)
                if !linked && group.count == 1 {
                    matches.append((range, group[0].id))
                    linked = true
                }
            }
        }
        var result = AttributedString()
        var start = text.startIndex
        for (range, id) in matches.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            result += AttributedString(String(text[start..<range.lowerBound]))
            var term = AttributedString(String(text[range]))
            term.link = url(turn: turn, id: id)
            term.underlineStyle = .single
            result += term
            start = range.upperBound
        }
        result += AttributedString(String(text[start...]))
        return result
    }
}

extension LocalStory {
    func recentScenes(_ story: StorySnapshot) throws -> [HistoryScene] {
        Array(try history(story, through: story.turnCount).prefix(5).reversed())
    }

    func termLinks(_ story: StorySnapshot, terms: Bool = true) async throws -> TranscriptLinks {
        var result = TranscriptLinks(revision: story.revision)
        let skipped = Int(story.turnCount) - story.messages.count / 2
        // The next turn's input freezes any edits made on the latest line.
        var roster = story.world?.mobs
        for i in stride(from: story.messages.count - 2, through: 0, by: -2) {
            await Task.yield()
            try Task.checkCancellation()
            let turn = UInt32(skipped + i / 2 + 1)
            let frame = try archive(story, turn: turn)
            let world = frame.after
            let cast = SceneCast(world, mobs: roster, turn: turn)
            roster = frame.before.mobs
            for j in i...(i+1) {
                result.casts[j] = cast
                if terms {
                    result.lines[j] = TranscriptLinks.annotate(story.messages[j].content, pages: world.pages, turn: turn)
                }
            }
        }
        if skipped == 0, let opening = story.opening {
            let world = try archive(story, turn: 0).after
            result.casts[-1] = SceneCast(world, mobs: roster, turn: 0)
            if terms { result.lines[-1] = TranscriptLinks.annotate(opening, pages: world.pages, turn: 0) }
        }
        return result
    }

    func sceneCast(_ story: StorySnapshot, turn: UInt32) throws -> SceneCast {
        let world = try archive(story, turn: turn).after
        var roster = story.world?.mobs
        if turn < story.turnCount { roster = try archive(story, turn: turn + 1).before.mobs }
        return SceneCast(world, mobs: roster, turn: turn)
    }
}

struct SceneLinks: ViewModifier {
    @ObservedObject var book: Book
    let story: StorySnapshot
    var enabled = true
    @State private var article: SceneArticle?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard enabled, url.scheme == "lorelia", url.host == "scene",
                      !book.busy, let local = book.local,
                      url.pathComponents.count == 3, let turn = UInt32(url.pathComponents[1])
                else { return .discarded }
                book.run("設定を読み込み中") {
                    let world = try await local.archive(story, turn: turn).after
                    if let page = world.page(url.lastPathComponent) {
                        article = SceneArticle(world: world, page: page, turn: turn)
                    }
                }
                return .handled
            })
            .sheet(item: $article) { item in
                ArticleSheet(item: item, memories: SharedHistory(local: book.local, story: story, turn: item.turn))
            }
    }
}

struct SceneArticle: Identifiable {
    let world: World
    let page: WikiPage
    let turn: UInt32
    var id: String { page.id }
}

struct ArticleSheet: View {
    let item: SceneArticle
    let memories: SharedHistory?
    @State private var path = [String]()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            WikiArticle(world: item.world, page: item.page, memories: memories) { path.append($0) }
                .navigationTitle(turnLabel(item.turn))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
                .navigationDestination(for: String.self) { id in
                    if let page = item.world.page(id) {
                        WikiArticle(world: item.world, page: page, memories: memories) { path.append($0) }
                    }
                }
        }.presentationDetents([.medium, .large]).readingAppearance()
    }
}
