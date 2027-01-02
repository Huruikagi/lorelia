import Foundation

extension World {
    static let pageLimit = Int(wikiPageLimit())
}

// Capture the same unsaved editor for both the request and the preview.
// The preview is local to its sheet and never enters the story archive.
struct ExpansionSource {
    let world: World
    let revision: String
    let mode: ExpansionMode
    private let recent: [String]

    init(world: World, story: StorySnapshot, mode: ExpansionMode) {
        self.world = world
        self.revision = story.revision
        self.mode = mode
        let replies = story.messages.filter { $0.role == "assistant" }.map(\.content)
        recent = Array(([story.opening].compactMap { $0 } + replies).suffix(3))
    }

    func request() throws -> Generation {
        try planExpansion(world: world, mode: mode, recent: recent)
    }

    func preview(_ stream: StoryStream) throws -> ExpansionReview {
        guard stream.completed else { throw Failure("提案の生成が途中で止まりました。設定集は変更していません。") }
        do {
            let proposal = try parseExpansion(text: stream.text, world: world, mode: mode)
            return ExpansionReview(source: self, proposal: proposal)
        } catch {
            throw Failure("重複や追記先、提案の形式を確認できませんでした。設定集は変更していません。もう一度お試しください。")
        }
    }
}

struct ExpansionReview {
    let source: ExpansionSource
    let proposal: ExpansionProposal

    var newPages: ArraySlice<WikiPage> { proposal.world.pages.dropFirst(source.world.pages.count) }
    var focus: WikiPage? { proposal.focus.flatMap { source.world.page($0) } }

    @MainActor func adopt(into book: Book) throws {
        guard !book.busy, !book.reading, !book.creating, book.proposal == nil,
              book.story?.revision == source.revision, book.editor == source.world else {
            throw Failure("提案を作った後に設定が変わりました。最新の設定からもう一度お試しください。")
        }
        book.editor = proposal.world
    }
}
