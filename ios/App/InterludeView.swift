import SwiftUI

extension Interlude: Identifiable {
    public var id: String { "\(turn)/\(person)" }

    func period(era: String) -> String {
        let start = storyDate(value: since, era: era)
        let end = since.prefix(10) == at.prefix(10) ? String(at.suffix(5)) : storyDate(value: at, era: era)
        return start + " 〜 " + end
    }
}

// History and person pages respect their archive cutoff. The transcript and
// calendar batch their own visible ranges.
struct InterludeShelf: View {
    @ObservedObject var book: Book
    let first: UInt32
    let through: UInt32
    var person: String? = nil
    @State private var items: [Interlude] = []
    @State private var loadedKey = ""
    @State private var failed = false

    private var revision: String { book.story?.revision ?? "" }
    private var key: String { "\(revision)/\(first)/\(through)/\(person ?? "")" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if loadedKey == key {
                InterludeLinks(book: book, revision: revision, items: items, showReport: person != nil)
            } else if failed {
                Text("幕間を読み込めませんでした。").font(.footnote).foregroundStyle(Color.warningText)
            }
        }.task(id: key) {
            guard let local = book.local else { return }
            failed = false
            do {
                let list = try await local.interludes(revision, first: first, through: through, person: person)
                try Task.checkCancellation()
                items = list
                loadedKey = key
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct InterludeLinks: View {
    @ObservedObject var book: Book
    let revision: String
    let items: [Interlude]
    var showReport = false
    @State private var selection: Interlude?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items) { item in
                link(item)
            }
        }
        .sheet(item: $selection) { item in
            InterludeReader(book: book, revision: revision, item: item)
        }
    }

    private func link(_ item: Interlude) -> some View {
        Button {
            book.draftCursor.finishTyping()
            selection = item
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "moon.stars.fill").foregroundStyle(Color.pine)
                VStack(alignment: .leading, spacing: 5) {
                    Text("幕間　\(item.name)の視点").font(.subheadline.bold()).foregroundStyle(Color.pine)
                    if showReport { Text(item.report).font(.callout).lineLimit(2) }
                    Text(item.period(era: book.story?.world?.timeline.era ?? ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.pine)
            }
            .multilineTextAlignment(.leading)
            .padding(14).background(Color.pine.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain).disabled(book.busy)
    }
}

struct InterludeReader: View {
    @ObservedObject var book: Book
    let revision: String
    let item: Interlude
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var portrait: WikiPage?
    @State private var loaded = false
    @State private var failed = false
    @State private var requested = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            if let portrait {
                                Portrait(parts: portrait.portraitParts, size: 54, photo: portrait.photo)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name + "の視点").font(.title2.bold())
                                Text(item.period(era: book.story?.world?.timeline.era ?? ""))
                                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        if text == nil {
                            Text(item.report).font(.callout).lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    if failed || book.story?.revision != revision {
                        Text("幕間を開けませんでした。いったん閉じて、もう一度お試しください。")
                    } else if !loaded {
                        ProgressView()
                    } else if let text {
                        Divider()
                        StoryText(text)
                    } else if book.busy {
                        GenerationProgress(book: book)
                    } else {
                        invitation
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .background(Color.paper)
            .navigationTitle("幕間").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }.disabled(book.busy)
                }
            }
        }.readingAppearance()
        .interactiveDismissDisabled(book.busy)
        .task {
            guard let local = book.local, let story = book.story, story.revision == revision else {
                failed = true
                return
            }
            do {
                text = try await local.reading(revision, item)
                loaded = true
                portrait = try? await local.archive(story, turn: item.turn).after.page(item.person)
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("別行動のあいだに").font(.headline)
            Text("本編で明かされた出来事を、\(item.name)の視点で短編にします。作中の時間は進まず、ここで読んだことは主人公の記憶に加わりません。")
                .font(.callout).lineSpacing(4)
            Text("初回のみ、人物名・期間・上の報告をOpenAIに送信し、ChatGPTの利用枠を使います。次回からは保存した文章を開きます。")
                .font(.footnote).foregroundStyle(.secondary)
            if requested && !book.error.isEmpty {
                Text(book.error).font(.footnote).foregroundStyle(Color.warningText)
            }
            if !book.consent || book.model.isEmpty {
                Text("本編でモデルの選択と送信の同意を確認してください。").font(.footnote)
            }
            Button {
                requested = true
                book.readInterlude(item, revision: revision) { text = $0 }
            } label: {
                Label("幕間を生成して読む", systemImage: "moon.stars.fill")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }.buttonStyle(.borderedProminent).disabled(!book.canGenerate)
        }
    }
}
