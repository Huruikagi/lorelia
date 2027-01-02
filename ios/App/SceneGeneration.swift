import Foundation

// Capture the player's preferences once, before preparing the turn. Apply them
// to fresh requests only: a time correction already contains the direction.
struct SceneDirection {
    let acting: Acting
    let mismatch: Mismatch
    let narration: Narration
    let instruction: String

    func apply(to request: Generation) -> Generation {
        directScene(request: request, acting: acting, mismatch: mismatch,
                    narration: narration, direction: instruction)
    }
}

@MainActor
struct SceneGeneration {
    enum Outcome {
        case saved(StorySnapshot)
        case clarification(String)
    }

    let book: Book
    let local: LocalStory
    let turn: PendingTurn
    let direction: SceneDirection
    #if LORELIA_DEBRIEF
    var review: GenerationReview?
    #endif

    // A search and a time correction share a single follow-up. Neither path
    // can start a third request. Keep the same pending turn until it commits.
    func run(generate: @MainActor (Generation) async throws -> StoryStream) async throws -> Outcome {
        @MainActor func ask(_ request: Generation) async throws -> StoryStream {
            let response = try await generate(request)
            #if LORELIA_DEBRIEF
            review?.receive(request, response)
            #endif
            return response
        }

        let first = direction.apply(to: turn.request())
        let canAsk = direction.mismatch == .ask && first.input.count > 1
        let response = try await ask(first)

        let followUp: Generation
        let previous = book.metrics
        let metricsHeader: String
        if response.text.trimmed.hasPrefix("【検索】") {
            book.generating = true
            book.stage = "過去の場面と設定を検索中"
            let found = try await search(response.text)
            book.stage = "記録を確かめて続きを生成中"
            followUp = direction.apply(to: found)
            metricsHeader = "検索の依頼\n" + previous + "\n\n検索後の応答\n"
        } else {
            do {
                return try await resolve(response, canAsk: canAsk)
            } catch StoryError.TimelineMismatch {
                book.pending = ""
                book.generating = true
                book.stage = "作中の時間を確認して再生成中"
                var retry = first
                retry.instructions += "\n作中日時と記録が合わなかったため、検索せず最初から描き直します。予約を時刻順に見直し、末尾atまでの全件だけをhappenedに入れ、別行動の関係者も更新します。応答が必要ならそこで止め、未公開の内容を伏せます。"
                followUp = retry
                metricsHeader = "初回の応答\n" + previous + "\n\n時間を確認した応答\n"
                #if LORELIA_DEBRIEF
                review?.retry()
                #endif
            }
        }

        let final = try await ask(followUp)
        book.metrics = metricsHeader + book.metrics
        return try await resolve(final, canAsk: canAsk)
    }

    private func search(_ text: String) async throws -> Generation {
        do {
            let lookup = try await local.lookup(turn, response: text)
            #if LORELIA_DEBRIEF
            review?.search(lookup)
            #endif
            return lookup.request
        } catch StoryError.InvalidRecord {
            #if LORELIA_DEBRIEF
            review?.search(nil)
            #endif
            throw StoryError.InvalidRecord
        }
    }

    private func resolve(_ response: StoryStream, canAsk: Bool) async throws -> Outcome {
        if canAsk, let question = Self.clarification(visibleScene(text: response.text)) {
            #if LORELIA_DEBRIEF
            review?.check(.clarification)
            #endif
            return .clarification(question)
        }

        book.stage = "物語を保存中"
        do {
            let saved = try await local.finish(turn, stream: response)
            #if LORELIA_DEBRIEF
            review?.check(.saved)
            #endif
            return .saved(saved)
        } catch let error as StoryError {
            #if LORELIA_DEBRIEF
            review?.rejected(error)
            #endif
            throw error
        }
    }

    static func clarification(_ text: String) -> String? {
        let marker = "【確認】"
        guard text.trimmed.hasPrefix(marker) else { return nil }
        let question = String(text.trimmed.dropFirst(marker.count)).trimmed
        return question.isEmpty ? "行動が設定と食い違っています。入力を見直してください。" : question
    }
}
