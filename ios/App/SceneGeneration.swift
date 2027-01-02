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

    // Keep any lookup and dice result when a schedule needs a corrected ending.
    func run(generate: @MainActor (Generation) async throws -> StoryStream) async throws -> Outcome {
        @MainActor func ask(_ request: Generation) async throws -> StoryStream {
            let response = try await generate(request)
            #if LORELIA_DEBRIEF
            review?.receive(request, response)
            #endif
            return response
        }

        let chance = book.vault.chance
        if chance != .off { try await local.prepareTables(turn) }
        let first = direction.apply(to: turn.request())
        let canAsk = direction.mismatch == .ask && first.input.count > 1
        var request = turn.chanceRequest(request: first, chance: chance)
        var response = try await ask(request)
        var metrics = ""
        let searched = response.text.trimmed.hasPrefix("【検索】")
        if searched {
            metrics += "検索の依頼\n" + book.metrics + "\n\n検索後の応答\n"
            book.generating = true
            book.stage = "過去の場面と設定を検索中"
            let found = try await search(response.text)
            book.stage = "記録を確かめて続きを生成中"
            request = turn.chanceRequest(request: direction.apply(to: found), chance: chance)
            response = try await ask(request)
        }
        let rolled = response.text.trimmed.hasPrefix("【ダイス】")
        if rolled {
            try Task.checkCancellation()
            do {
                guard chance != .off, response.completed else { throw StoryError.InvalidRecord }
                request = try turn.rollDice(request: request, response: response.text)
            } catch {
                #if LORELIA_DEBRIEF
                review?.check(.invalidDice)
                #endif
                throw Failure("ダイスの判定条件を確認できませんでした。場面は変更していません。")
            }
            metrics += "ダイスの依頼\n" + book.metrics + "\n\n判定後の応答\n"
            book.generating = true
            book.stage = "判定結果から続きを生成中"
            response = try await ask(request)
        }
        let initial = book.metrics
        book.metrics = metrics + initial
        do {
            return try await resolve(response, canAsk: canAsk)
        } catch StoryError.TimelineMismatch {
            let correction = turn.scheduleCorrection()
            guard correction != nil || (!searched && !rolled) else { throw StoryError.TimelineMismatch }
            book.pending = ""
            book.generating = true
            book.stage = "作中の時間と出来事を確認して再生成中"
            var retry = correction == nil ? first : request
            if let correction {
                // Only keep changes from the same instant. A rejected future
                // scene must never supply facts to an earlier interruption.
                var facts = correction
                if turn.keepSceneChanges(), let marker = response.text.range(of: "【記録】") {
                    facts += "\n同時刻の下書きの記録（資料）。成立に必要な変化を一度だけ引き継ぎ、引用は新しい本文に合わせます。\n"
                    facts += String(response.text[marker.upperBound...])
                }
                retry.input.append(StoryMessage(role: "user", content: facts))
                retry.instructions += "\n端末の確定結果のatで必ず終えます。pauseがtrueなら本人の判断が必要な場面を描いてpauseに引用します。privateと非公開項目は伏せ、発生指示の全件を描写してconditions.firedに本文の引用を残し、定期の支払いなどを再計上せず、ダイスを追加しません。"
            }
            retry.instructions += "\n作中日時と記録が合わなかったため、検索せず最初から描き直します。予約を時刻順に見直し、末尾atまでの全件だけをhappenedに入れ、別行動の関係者も更新します。応答が必要ならそこで止め、未公開の内容を伏せます。"
            #if LORELIA_DEBRIEF
            review?.retry()
            #endif
            let final = try await ask(retry)
            book.metrics = "初回の応答\n" + initial + "\n\n時間を確認した応答\n" + book.metrics
            return try await resolve(final, canAsk: canAsk)
        }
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
