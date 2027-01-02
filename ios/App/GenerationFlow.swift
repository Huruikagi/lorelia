import Foundation

extension Book {
    func reportWorld(_ title: String, units: Int64, pages: Int) {
        guard buildingWorld else { return }
        if pages != pageCount { pageCount = pages }
        if units > worldUnits { worldUnits = units }
        lifetime?.report(title, step: worldUnits, pages: pages)
    }

    private func generate(_ request: Generation, showText: Bool) async throws -> StoryStream {
        try Task.checkCancellation()
        let payload = Service.Payload(model: model, request: request)
        let active = try await session()
        try Task.checkCancellation()
        var counter = PageCounter()
        var started = false
        let (response, elapsed) = try await Service.generate(active, payload: payload) { text, delta in
            if !started {
                started = true
                self.lifetime?.report("応答を受信中", step: self.buildingWorld ? 10 : 330)
            }
            if self.buildingWorld {
                counter.append(delta)
                let units = counter.units(for: self.detail)
                if units > self.worldUnits || counter.count != self.pageCount {
                    let label = counter.count == 0 ? "応答を受信中" : "設定集が\(counter.count)ページできました"
                    self.reportWorld(label, units: units, pages: counter.count)
                }
            }
            guard showText else { return }
            let body = visibleScene(text: text)
            if !"【確認】".hasPrefix(body.trimmed) && !body.trimmed.hasPrefix("【確認】") {
                if self.pending != body { self.pending = body }
                if self.stage != "場面の変化を記録中", text.contains("【記録】") {
                    self.stage = "場面の変化を記録中"
                }
            }
        }
        try Task.checkCancellation()
        if buildingWorld {
            stage = "設定を確認中"
            reportWorld(stage, units: 930, pages: pageCount)
        } else if !response.text.trimmed.hasPrefix("【検索】") {
            lifetime?.report("応答を確認中", step: 660)
        }
        generating = false
        metrics = String(format: "初動 %.2f秒　完了 %.2f秒", response.first ?? elapsed, elapsed) + "\n" + response.tokens
        return response
    }

    func plan() {
        guard canGenerate, let local, let story, !reading, proposal == nil else { return }
        let revising = !creating
        let text = (revising ? request : idea).trimmed
        guard !text.isEmpty, text.count <= 2000 else { return }
        let kind: GenerationKind = revising ? .revision : .world
        run(revising ? "修正案を考えています" : "世界を作っています", generation: kind) {
            let plan = try planWorld(idea: text, current: revising ? self.editor : nil, detail: self.detail, eraMode: self.eraMode)
            let result = try await self.generate(plan, showText: false)
            let world: World
            do {
                world = revising ? try parseRevision(text: result.text, current: self.editor)
                                 : try parseCreatedWorld(text: result.text, eraMode: self.eraMode)
            }
            catch { throw Failure("AIの応答から設定を読み取れませんでした。入力はそのままです。もう一度試してください。") }
            if revising {
                self.proposal = world
            } else {
                self.stage = "世界を保存中"
                self.reportWorld(self.stage, units: 970, pages: world.pages.count)
                let saved = try await local.apply(.create(world), to: story)
                self.worldUnits = 1000
                self.display(saved)
                await WorldNotice.send(kind: kind, savedID: saved.worldId)
            }
        }
    }

    func revisePage(_ page: WikiPage, instruction: String) {
        guard canGenerate, !reading, !creating, !instruction.trimmed.isEmpty else { return }
        var world = editor
        world.replacePage(page)
        guard world.complete else { return }
        let draft = world
        pageProposal = nil
        run("ページの修正案を考えています", generation: .page) {
            let plan = try planPage(world: draft, id: page.id, idea: instruction)
            let result = try await self.generate(plan, showText: false)
            do { self.pageProposal = try parsePage(text: result.text, world: draft, id: page.id) }
            catch { throw Failure("修正案を読み取れませんでした。編集中のページはそのままです。") }
        }
    }

    func saveSettings(returnToStory: Bool = false) {
        guard let story, let local, !reading, !creating else { return }
        let world = proposal ?? editor
        run("設定を保存中") {
            self.updateStory(try await local.save(story, world: world, photos: self.draftPhotos))
            if self.proposal != nil { self.request = "" }
            self.proposal = nil
            self.question = ""
            self.suggestions = []
            if returnToStory { self.closeStudio() }
        }
    }

    func readInterlude(_ item: Interlude, revision: String, onSaved: @escaping (String) -> Void) {
        guard canGenerate, let local, story?.revision == revision else { return }
        run("幕間を描いています", generation: .interlude) {
            if let text = try await local.reading(revision, item) {
                onSaved(text)
                return
            }
            let request = try await local.planReading(revision, item)
            // Leave the main scene's measurements and transcript untouched.
            let previous = self.metrics
            defer { self.metrics = previous }
            let stream = try await self.generate(request, showText: false)
            do {
                onSaved(try await local.finishReading(revision, item, stream: stream))
            } catch StoryError.InvalidRecord {
                throw Failure("幕間の本文を読み取れなかったため、保存しませんでした。")
            }
        }
    }

    func suggest() {
        guard canGenerate, reading, let local, let story else { return }
        run("候補を考えています", generation: .suggestions) {
            let request = try await local.suggestions(story)
            let result = try await self.generate(request, showText: false)
            self.suggestions = try parseSuggestions(text: result.text)
            self.panel = .suggestions
        }
    }

    func play(rewrite: Bool = false) {
        guard canGenerate, let local, let story, story.world != nil, proposal == nil,
              screen == .current else { return }
        let opening = story.opening == nil
        let text = draft
        let preference = narration
        let acting = self.acting
        let mismatch = self.mismatch
        let direction = rewrite ? rewriteDirection : opening ? "" : self.direction
        guard (opening || rewrite || validTurn), direction.count <= 500 else { return }
        rewriting = rewrite
        question = ""
        let kind: GenerationKind = rewrite ? .rewrite : opening ? .opening : .turn
        let stage = advance == nil ? "物語を生成中" : "時の流れを描いています"
        run(rewrite ? "別の応答を生成中" : opening ? "最初の場面を描いています" : stage, generation: kind) {
            var state = story
            if opening && self.unsaved {
                state = try await local.save(story, world: self.editor, photos: self.draftPhotos)
                self.updateStory(state)
            }
            let turn = try await local.prepare(state, text: opening ? nil : text, rewrite: rewrite)
            if let world = state.world {
                self.pendingCast = SceneCast(rewrite ? turn.startingWorld() : world)
            }
            func directed(_ request: Generation) -> Generation {
                directScene(request: request, acting: acting, mismatch: mismatch,
                            narration: preference, direction: direction)
            }
            #if LORELIA_DEBRIEF
            let review = self.debrief?.begin(turn: state.turnCount + (opening || rewrite ? 0 : 1),
                                             model: self.model, rewrite: rewrite)
            defer {
                if !Task.isCancelled, let review, self.consent {
                    self.debrief?.finish(review, session: self.vault.session)
                }
            }
            #endif
            @MainActor func ask(_ request: Generation) async throws -> StoryStream {
                let result = try await self.generate(request, showText: true)
                #if LORELIA_DEBRIEF
                review?.receive(request, result)
                #endif
                return result
            }
            @MainActor func save(_ result: StoryStream) async throws -> StorySnapshot {
                #if LORELIA_DEBRIEF
                do {
                    let snapshot = try await local.finish(turn, stream: result)
                    review?.check(.saved)
                    return snapshot
                } catch let error as StoryError {
                    switch error {
                    case .TimelineMismatch: review?.check(.timelineMismatch)
                    case .InvalidRecord: review?.check(.invalidRecord)
                    case .InvalidWorld: review?.check(.invalidWorld)
                    case .Empty: review?.check(.empty)
                    default: break
                    }
                    throw error
                }
                #else
                return try await local.finish(turn, stream: result)
                #endif
            }
            let request = directed(turn.request())
            var response = try await ask(request)
            let searched = response.text.trimmed.hasPrefix("【検索】")
            if searched {
                let searchMetrics = self.metrics
                self.generating = true
                self.stage = "過去の場面と設定を検索中"
                #if LORELIA_DEBRIEF
                let found: Generation
                do {
                    let lookup = try await local.searchDetails(turn, response: response.text)
                    review?.search(lookup)
                    found = lookup.request
                } catch StoryError.InvalidRecord {
                    review?.search(nil)
                    throw StoryError.InvalidRecord
                }
                #else
                let found = try await local.lookup(turn, response: response.text)
                #endif
                self.stage = "記録を確かめて続きを生成中"
                let followUp = directed(found)
                response = try await ask(followUp)
                self.metrics = "検索の依頼\n" + searchMetrics + "\n\n検索後の応答\n" + self.metrics
            }
            if mismatch == .ask, request.input.count > 1,
               let clarification = Self.clarification(visibleScene(text: response.text)) {
                #if LORELIA_DEBRIEF
                review?.check(.clarification)
                #endif
                self.question = clarification
                return
            }
            self.stage = "物語を保存中"
            let saved: StorySnapshot
            do {
                saved = try await save(response)
            } catch StoryError.TimelineMismatch where !searched {
                // A rejected transaction left the original turn intact. Share
                // the one follow-up budget with lookup and discard the draft.
                self.pending = ""
                self.generating = true
                self.stage = "作中の時間を確認して再生成中"
                let priorMetrics = self.metrics
                var retry = request
                retry.instructions += "\n作中日時と記録が合わなかったため、検索せず最初から描き直します。予約を時刻順に見直し、末尾atまでの全件だけをhappenedに入れ、別行動の関係者も更新します。応答が必要ならそこで止め、未公開の内容を伏せます。"
                #if LORELIA_DEBRIEF
                review?.retry()
                #endif
                let corrected = try await ask(retry)
                self.metrics = "初回の応答\n" + priorMetrics + "\n\n時間を確認した応答\n" + self.metrics
                if mismatch == .ask, request.input.count > 1,
                   let clarification = Self.clarification(visibleScene(text: corrected.text)) {
                    #if LORELIA_DEBRIEF
                    review?.check(.clarification)
                    #endif
                    self.question = clarification
                    return
                }
                self.stage = "物語を保存中"
                saved = try await save(corrected)
            }
            self.transcript = self.transcript.committing(saved, after: state)
            self.endInput(committed: true)
            self.updateStory(saved)
            if opening && !rewrite { self.draft = "" }
            self.suggestions = []
            self.idea = ""
            self.request = ""
        }
    }

    static func clarification(_ text: String) -> String? {
        let marker = "【確認】"
        guard text.trimmed.hasPrefix(marker) else { return nil }
        let question = String(text.trimmed.dropFirst(marker.count)).trimmed
        return question.isEmpty ? "行動が設定と食い違っています。入力を見直してください。" : question
    }
}
