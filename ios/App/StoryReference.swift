import SwiftUI

struct CurrentSituation: View {
    let clock: Timeline
    let showCalendar: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: showCalendar) {
                    Label(clock.date(clock.at), systemImage: "calendar")
                        .monospacedDigit().frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityHint("作中カレンダーを開きます")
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

struct TranscriptLinks {
    var revision: String?
    var lines: [Int: AttributedString] = [:]
    var casts: [Int: SceneCast] = [:]
    var rolls: [UInt32: DiceRoll] = [:]

    // Keep visible faces in place while the archive and term links reload.
    // Only a successful append or rewrite shares the previous scene prefix.
    func committing(_ saved: StorySnapshot, after prior: StorySnapshot) -> TranscriptLinks {
        var result = TranscriptLinks(revision: saved.revision)
        let latest = saved.messages.count - 1
        if revision == prior.revision, saved.worldId == prior.worldId {
            result.rolls = rolls.filter { $0.key < saved.turnCount }
            let shift = 2 * (Int(saved.turnCount) - Int(prior.turnCount))
                + prior.messages.count - saved.messages.count
            if shift == 0, latest >= 0 {
                result.casts[-1] = casts[-1]
                result.lines[-1] = lines[-1]
            }
            for index in saved.messages.indices.dropLast(2) {
                result.casts[index] = casts[index + shift]
                result.lines[index] = lines[index + shift]
            }
        }
        if let world = saved.world {
            let cast = SceneCast(world, turn: saved.turnCount)
            result.casts[latest] = cast
            if latest > 0 { result.casts[latest - 1] = cast }
        }
        return result
    }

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
    func termLinks(_ story: StorySnapshot, terms: Bool = true) async throws -> TranscriptLinks {
        var result = TranscriptLinks(revision: story.revision)
        let skipped = Int(story.turnCount) - story.messages.count / 2
        // The next turn's input freezes any edits made on the latest line.
        var roster = story.world
        for i in stride(from: story.messages.count - 2, through: 0, by: -2) {
            await Task.yield()
            try Task.checkCancellation()
            let turn = UInt32(skipped + i / 2 + 1)
            let frame = try archive(story, turn: turn)
            result.rolls[turn] = frame.roll
            let world = frame.after
            let cast = SceneCast(world, roster: roster, turn: turn)
            roster = frame.before
            for j in i...(i+1) {
                result.casts[j] = cast
                if terms {
                    result.lines[j] = TranscriptLinks.annotate(story.messages[j].content, pages: world.pages, turn: turn)
                }
            }
        }
        if skipped == 0, let opening = story.opening {
            let frame = try archive(story, turn: 0)
            result.rolls[0] = frame.roll
            let world = frame.after
            result.casts[-1] = SceneCast(world, roster: roster, turn: 0)
            if terms { result.lines[-1] = TranscriptLinks.annotate(opening, pages: world.pages, turn: 0) }
        }
        return result
    }

    func sceneCast(_ story: StorySnapshot, turn: UInt32) throws -> SceneCast {
        let world = try archive(story, turn: turn).after
        var roster = story.world
        if turn < story.turnCount { roster = try archive(story, turn: turn + 1).before }
        return SceneCast(world, roster: roster, turn: turn)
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
                ArticleSheet(item: item, memories: SharedHistory(local: book.local, story: story, turn: item.turn, book: book))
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
    @State private var path = [WikiRoute]()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            WikiArticle(world: item.world, page: item.page, memories: memories) { path.append(.article($0)) }
                .navigationTitle(turnLabel(item.turn))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
                .wikiDestinations(world: item.world, memories: memories, path: $path) { page in
                    WikiArticle(world: item.world, page: page, memories: memories) { path.append(.article($0)) }
                }
        }.presentationDetents([.medium, .large]).readingAppearance()
    }
}
