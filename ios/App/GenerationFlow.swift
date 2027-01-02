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
        } else if !response.text.trimmed.hasPrefix("【検索】") && !response.text.trimmed.hasPrefix("【ダイス】") {
            lifetime?.report("応答を確認中", step: 660)
        }
        generating = false
        metrics = String(format: "初動 %.2f秒　完了 %.2f秒", response.first ?? elapsed, elapsed) + "\n" + response.tokens
        return response
    }

    private func generate<T>(_ request: Generation, kind: GenerationKind, expansion: ExpansionMode? = nil,
                             turn: UInt32? = nil, validate: @MainActor (StoryStream) async throws -> T) async throws -> T {
        #if LORELIA_DEBRIEF
        let review = DebriefTarget(kind: kind, expansion: expansion).flatMap {
            consent ? debrief?.begin(target: $0, turn: turn, model: model) : nil
        }
        #endif
        let stream = try await generate(request, showText: false)
        #if LORELIA_DEBRIEF
        if let review {
            defer {
                if !Task.isCancelled, consent { debrief?.finish(review, session: vault.session) }
            }
            return try await review.resolve(request, stream, using: validate)
        }
        #endif
        return try await validate(stream)
    }

    func plan() {
        guard canGenerate, let local, let story, !reading, proposal == nil else { return }
        let revising = !creating
        let text = (revising ? request : idea).trimmed
        guard !text.isEmpty, text.count <= 2000 else { return }
        let kind: GenerationKind = revising ? .revision : .world
        run(revising ? "修正案を考えています" : "世界を作っています", generation: kind) {
            let plan = try planWorld(idea: text, current: revising ? self.editor : nil, detail: self.detail, eraMode: self.eraMode)
            try await self.generate(plan, kind: kind) { result in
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
    }

    func expand(_ mode: ExpansionMode, onReady: @escaping (ExpansionReview) -> Void) {
        guard canGenerate, let story, !reading, !creating, proposal == nil,
              editor.complete, editor.pages.count < World.pageLimit else { return }
        let source = ExpansionSource(world: editor, story: story, mode: mode)
        run("設定のつながりを考えています", generation: .expansion) {
            let request = try source.request()
            let previous = self.metrics
            defer { self.metrics = previous }
            let review = try await self.generate(request, kind: .expansion, expansion: mode) {
                try source.preview($0)
            }
            try Task.checkCancellation()
            onReady(review)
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
            self.pageProposal = try await self.generate(plan, kind: .page) { result in
                do { return try parsePage(text: result.text, world: draft, id: page.id) }
                catch { throw Failure("修正案を読み取れませんでした。編集中のページはそのままです。") }
            }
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
            do {
                let text = try await self.generate(request, kind: .interlude, turn: item.turn) {
                    try await local.finishReading(revision, item, stream: $0)
                }
                onSaved(text)
            } catch StoryError.InvalidRecord {
                throw Failure("幕間の本文を読み取れなかったため、保存しませんでした。")
            }
        }
    }

    func suggest() {
        guard canGenerate, reading, let local, let story else { return }
        run("候補を考えています", generation: .suggestions) {
            let request = try await local.suggestions(story)
            self.suggestions = try await self.generate(request, kind: .suggestions, turn: story.turnCount) {
                try parseSuggestions(text: $0.text)
            }
            self.panel = .suggestions
        }
    }

    func play(rewrite: Bool = false) {
        guard canGenerate, let local, let story, story.world != nil, proposal == nil,
              screen == .current else { return }
        let opening = story.opening == nil
        let text = draft
        let direction = rewrite ? rewriteDirection : opening ? "" : self.direction
        guard (opening || rewrite || validTurn), direction.count <= 500 else { return }
        let intent = SceneDirection(acting: acting, mismatch: mismatch, narration: narration, instruction: direction)
        rewriting = rewrite
        if rewrite { dreams.cancel() }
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
            #if LORELIA_DEBRIEF
            let review = self.debrief?.begin(turn: state.turnCount + (opening || rewrite ? 0 : 1),
                                             model: self.model, rewrite: rewrite)
            defer {
                if !Task.isCancelled, let review, self.consent {
                    self.debrief?.finish(review, session: self.vault.session)
                }
            }
            let scene = SceneGeneration(book: self, local: local, turn: turn, direction: intent, review: review)
            #else
            let scene = SceneGeneration(book: self, local: local, turn: turn, direction: intent)
            #endif
            let outcome = try await scene.run { try await self.generate($0, showText: true) }
            let saved: StorySnapshot
            switch outcome {
            case .clarification(let question):
                self.question = question
                return
            case .saved(let snapshot):
                saved = snapshot
            }
            self.transcript = self.transcript.committing(saved, after: state)
            self.endInput(committed: true)
            self.updateStory(saved)
            if !opening { self.startDream(manual: false) }
            if opening && !rewrite { self.draft = "" }
            self.suggestions = []
            self.idea = ""
            self.request = ""
        }
    }
}
