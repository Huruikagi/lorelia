import Foundation

extension Book {
    private func generate(_ request: Generation, showText: Bool) async throws -> StoryStream {
        try Task.checkCancellation()
        let payload = Service.Payload(model: model, request: request)
        let active = try await session()
        try Task.checkCancellation()
        let (response, elapsed) = try await Service.generate(active, payload: payload) {
            guard showText else { return }
            let body = visibleScene(text: $0)
            if !"【確認】".hasPrefix(body.trimmed) && !body.trimmed.hasPrefix("【確認】") {
                if self.pending != body { self.pending = body }
                if self.stage != "場面の変化を記録中", $0.contains("【記録】") {
                    self.stage = "場面の変化を記録中"
                }
            }
        }
        try Task.checkCancellation()
        generating = false
        metrics = String(format: "初動 %.2f秒　完了 %.2f秒", response.first ?? elapsed, elapsed) + "\n" + response.tokens
        return response
    }

    func plan() {
        guard canGenerate, let local, let story, !reading, proposal == nil else { return }
        let revising = !creating
        let text = (revising ? request : idea).trimmed
        guard !text.isEmpty, text.count <= 2000 else { return }
        generating = true
        buildingWorld = true
        run(revising ? "修正案を考えています" : "世界を作っています") {
            let plan = try planWorld(idea: text, current: revising ? self.editor : nil, detail: self.detail)
            let result = try await self.generate(plan, showText: false)
            let world: World
            do {
                world = revising ? try parseRevision(text: result.text, current: self.editor)
                                 : try parseWorld(text: result.text)
            }
            catch { throw Failure("AIの応答から設定を読み取れませんでした。入力はそのままです。もう一度試してください。") }
            if revising {
                self.proposal = world
            } else {
                self.display(try await local.apply(.create(world), to: story))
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
        generating = true
        run("ページの修正案を考えています") {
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
            self.updateStory(try await local.save(story, world: world))
            if self.proposal != nil { self.request = "" }
            self.proposal = nil
            self.question = ""
            self.suggestions = []
            if returnToStory { self.closeStudio() }
        }
    }

    func suggest() {
        guard canGenerate, reading, let local, let story else { return }
        generating = true
        run("候補を考えています") {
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
        let text = draft.trimmed
        guard opening || rewrite || (!text.isEmpty && text.count <= 2000) else { return }
        generating = true
        rewriting = rewrite
        question = ""
        run(rewrite ? "別の応答を生成中" : opening ? "最初の場面を描いています" : "物語を生成中") {
            var state = story
            if opening && self.unsaved {
                state = try await local.save(story, world: self.editor)
                self.updateStory(state)
            }
            let turn = try await local.prepare(state, text: opening ? nil : text, rewrite: rewrite)
            let request = directScene(request: turn.request(), acting: self.acting, mismatch: self.mismatch)
            var response = try await self.generate(request, showText: true)
            if response.text.trimmed.hasPrefix("【検索】") {
                let searchMetrics = self.metrics
                self.generating = true
                self.stage = "過去の場面と設定を検索中"
                let found = try await local.lookup(turn, response: response.text)
                self.stage = "記録を確かめて続きを生成中"
                let followUp = directScene(request: found, acting: self.acting, mismatch: self.mismatch)
                response = try await self.generate(followUp, showText: true)
                self.metrics = "検索の依頼\n" + searchMetrics + "\n\n検索後の応答\n" + self.metrics
            }
            if self.mismatch == .ask, request.input.count > 1,
               let clarification = Self.clarification(visibleScene(text: response.text)) {
                self.question = clarification
                return
            }
            self.stage = "物語を保存中"
            self.updateStory(try await local.finish(turn, stream: response))
            if !rewrite { self.draft = "" }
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
