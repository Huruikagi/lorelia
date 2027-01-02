import XCTest
import SwiftUI
import UIKit
@testable import Lorelia

final class ScreenTests: XCTestCase {
    @MainActor func testWikiScreensLayOutAtPhoneWidth() async throws {
        let book = Book()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "preview", root: root)
        let story = try await StoryFixtures.longStory(local, turns: 3)
        book.local = local
        book.display(story)
        var world = try StoryFixtures.sample()
        // IDs are random; pin the portrait so repeated snapshots are comparable.
        world.pages[0].avatar = avatarPresets()[4]
        let before = world
        var hero = world.pages[0]
        hero.sections = [
            WikiSection(heading: "基本情報", body: "王都と港町を行き来する行商人。28歳。", links: []),
            WikiSection(heading: "来歴", body: "かつて[[北門]]を守る衛兵だった。辞めた理由は同僚にも話していない。", links: []),
            WikiSection(heading: "口調", body: "困ったときほど丁寧な言葉を使う。", links: [])
        ]
        world.replacePage(hero)
        world.timeline = Timeline(at: "0042-03-31 18:30", era: "王国暦", summary: "日没直後。ミナが門の外で待っている。", rules: [
            RuleChange(topic: "北門の通行", previous: "日没になると閉門", next: "常時開放", decided: "0042-03-30 12:00", starts: "0042-04-01 00:00")
        ])
        book.editor = world
        book.consent = true
        book.applyCatalog([Model(slug: "preview", display_name: "プレビュー", visibility: "list")])
        book.draft = "門のすき間から外をうかがう。"
        let opening = try XCTUnwrap(story.opening)
        let settings = StoryPanel(book: book, panel: .display)
        let transcript = StoryPage(book: book, story: story, opening: opening)
            .background(Color.paper).readingAppearance()
        let suite = "display-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let start = Date(timeIntervalSince1970: 1_798_761_600)
        var trace = GenerationTrace(operation: "世界を作っています", estimate: Detail.deep.estimate, started: start)
        trace.pages = 5
        trace.stage = "設定集が5ページできました"
        trace.result = "短時間の実行枠が期限切れ"
        trace.lastProgress = start.addingTimeInterval(23)
        trace.ended = start.addingTimeInterval(30)
        let cast = SceneCast(speakers: [
            SceneSpeaker(name: "ミナ", parts: avatarPresets()[0]),
            SceneSpeaker(name: "ルカ", parts: avatarPresets()[1])
        ])
        let lines = "西の空に、最後の光が残っていた。\nミナ「待って。門が閉まる前に、この手紙だけでも届けないと」\nルカ「僕も一緒に行くよ」\n二人は顔を見合わせた。\n「そこで何をしている？」"
        // The first and last speakers have no text link on their names.
        var exchangeWorld = world
        exchangeWorld.pages[0].avatar = avatarPresets()[0]
        exchangeWorld.replacePage(WikiPage(id: "luka", title: "ルカ", category: "人物", shortName: "",
                                           avatar: avatarPresets()[1], photo: nil, sections: []))
        let exchanges = TranscriptLinks.annotate(
            "ミナは門を指さした。\nミナ「北門で会える？」\nルカ「日暮れに行くよ」\nミナ「待ってるね」",
            pages: exchangeWorld.pages, turn: 2)
        let exchangeCast = SceneCast(exchangeWorld, turn: 2)
        XCTAssertEqual(exchangeCast.blocks(exchanges, hideNames: true).compactMap { $0.speaker?.link?.lastPathComponent },
                       [world.player, "luka", world.player])
        let alignment = Dialogue(text: exchanges, cast: exchangeCast)
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper).readingAppearance()
        let fullName = "エリザベート・フォン・ローゼン"
        let speakers = SceneCast(speakers: [
            SceneSpeaker(name: fullName, parts: avatarPresets()[2], shortName: "リゼ"),
            SceneSpeaker(name: "カイ", parts: avatarPresets()[4])
        ])
        let passage = VStack(alignment: .leading, spacing: 18) {
            Dialogue(text: AttributedString("鐘が三度鳴った。宿の扉が開き、潮の匂いがふわりと流れ込んだ。\n\(fullName)「ただいま！」\nカイ「ずいぶん遅かったな」"), cast: speakers)
            Dialogue(text: AttributedString("「それで、船員には会えた？」"), cast: speakers, player: true)
            Dialogue(text: AttributedString("リゼはうなずき、濡れた地図を広げた。\n\(fullName)「明日の朝、船を出すって。でもね、行き先を聞いたら、急に声をひそめて、この島を指さしたの」"), cast: speakers)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper).readingAppearance()
        let mobDB = LocalStory(subject: "mob-preview", root: root)
        let mobEmpty = try await mobDB.load()
        let mobSaved = try await mobDB.save(mobEmpty, world: StoryFixtures.sample())
        let mobDraft = try await mobDB.prepare(mobSaved)
        let mobState = try await mobDB.finish(mobDraft, stream: StoryFixtures.mobScene())
        let mobWorld = try XCTUnwrap(mobState.world)
        let mobBook = Book()
        mobBook.display(mobState)
        let mobDialogue = Dialogue(text: AttributedString(StoryFixtures.goblins), cast: SceneCast(mobWorld))
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper)
        let png = try XCTUnwrap(avatarPng(parts: avatarPresets()[1], size: 512))
        let imported = try PortraitInput.decode(png)
        let key = UUID().uuidString
        var person = hero
        person.photo = key
        let source = PortraitSource(local: nil, drafts: [key: png])
        let article = NavigationStack { WikiArticle(world: world, page: person) { _ in } }
            .environment(\.portraitSource, source).tint(.pine)
        let editor = WikiEditor(book: book, page: person) { _ in }.environment(\.portraitSource, source)
        let boy = try XCTUnwrap(mobStyles().first { $0.name == "少年" })
        let preview = DialoguePreview().padding(18).background(Color.paper).readingAppearance()
        let journalLocal = LocalStory(subject: "journal-preview", root: root)
        let journalBook = Book(defaults: defaults)
        journalBook.local = journalLocal
        let journalState = try await StoryFixtures.journal(journalLocal)
        journalBook.display(journalState)
        try journalBook.saveNarration(Narration(length: .immersive, style: "会話は軽快に。気持ちは直接説明せず、目線や指先の動き、返事までの間で伝えてほしい。"))
        let walkDB = LocalStory(subject: "walk-preview", root: root)
        let walkState = try await StoryFixtures.friendship(walkDB)
        let walkWorld = try XCTUnwrap(walkState.world)
        let friend = try XCTUnwrap(walkWorld.pages.last)
        let walk = try XCTUnwrap(SharedHistory(local: walkDB, story: walkState))
        let milestones = try await walk.load(player: walkWorld.player, person: friend.id)
        let profile = NavigationStack { WikiArticle(world: walkWorld, page: friend, memories: walk) { _ in } }.readingAppearance()
        let historyList = SharedHistoryList(history: walk, person: friend, clock: walkWorld.timeline, moments: milestones)
        var castWorld = walkWorld
        castWorld.pages[0].avatar = avatarPresets()[4]
        var captain = friend
        captain.id = "captain"
        captain.title = "エドガー隊長"
        captain.avatar = avatarPresets()[3]
        captain.sections[0].body = "王都警備隊を率いる。"
        var brother = friend
        brother.id = "brother"
        brother.title = "ルカ"
        brother.avatar = avatarPresets()[1]
        brother.sections[0].body = "港町を巡る行商人。"
        var guardPage = friend
        var relations = WikiSection(heading: "人間関係", body: "", links: [])
        relations.addRelation(to: captain, arrow: "→", label: "剣の師として尊敬している")
        relations.addRelation(to: brother, arrow: "↔", label: "姉弟。月に一度、手紙を交わす")
        guardPage.sections.append(relations)
        castWorld.replacePage(captain)
        castWorld.replacePage(brother)
        castWorld.replacePage(guardPage)
        let map = mapScreen(castWorld, history: walk, routes: [.map(guardPage.id)])
        let reversed = mapScreen(castWorld, history: walk, routes: [.article(guardPage.id), .map(guardPage.id), .map(captain.id)])
        let trailDB = LocalStory(subject: "trail-preview", root: root)
        let trailBook = Book(defaults: defaults)
        trailBook.local = trailDB
        trailBook.display(try await StoryFixtures.longStory(trailDB, turns: 9))
        let branchDB = LocalStory(subject: "branch-preview", root: root)
        let branchBook = Book(defaults: defaults)
        branchBook.local = branchDB
        let original = try await StoryFixtures.longStory(branchDB, turns: 9)
        branchBook.display(try await branchDB.apply(.branch(1, "約束を守る旅"), to: original))
        let openingDB = LocalStory(subject: "opening-preview", root: root)
        let openingBook = Book(defaults: defaults)
        openingBook.local = openingDB
        let first = try await StoryFixtures.longStory(openingDB, turns: 0)
        openingBook.display(first)
        openingBook.consent = true
        openingBook.applyCatalog(book.choices)
        let openingPage = StoryPage(book: openingBook, story: first, opening: try XCTUnwrap(first.opening))
            .background(Color.paper).readingAppearance()
        let waitBook = Book(defaults: defaults)
        waitBook.display(first)
        waitBook.draft = "【リゼが帰ってくるまで】宿で旅の支度をする。"
        let dateBook = Book(defaults: defaults)
        dateBook.display(first)
        dateBook.draft = "【42年4月3日 07:00まで】宿で旅の支度をする。"
        let calendarLocal = LocalStory(subject: "calendar-preview", root: root)
        let calendarBook = Book(defaults: defaults)
        calendarBook.local = calendarLocal
        calendarBook.display(try await StoryFixtures.calendar(calendarLocal))
        let calendarPage = JournalView(book: calendarBook, local: calendarLocal, path: [.calendar])
        let side = LocalStory(subject: "interlude-preview", root: root)
        let (sideState, item) = try await StoryFixtures.interlude(side)
        let sideBook = Book(defaults: defaults)
        sideBook.local = side
        sideBook.display(sideState)
        sideBook.consent = true
        sideBook.applyCatalog([Model(slug: "preview", display_name: nil, visibility: nil)])
        let savedSide = LocalStory(subject: "saved-interlude-preview", root: root)
        let (savedState, savedItem) = try await StoryFixtures.interlude(savedSide)
        let savedBook = Book(defaults: defaults)
        savedBook.local = savedSide
        savedBook.display(savedState)
        _ = try await savedSide.finishReading(savedState.revision, savedItem, stream: StoryStream(text: """
        潮の匂いが、リゼの袖にまで染みついていた。何度も行き来した桟橋の先で、ようやく見覚えのある背中を見つけた。
        「あの、船はいつ出るの？」
        振り返った船員は、目を細めてこちらを見た。
        「明日の朝だよ」
        その一言を聞いたとたん、足の裏がじんと痛みだした。ずいぶん歩いたんだな、とリゼは思った。
        """, completed: true))
        #if LORELIA_DEBRIEF
        let center = try XCTUnwrap(sideBook.debrief)
        let developerScreens = [
            ("debrief", AnyView(StoryPanel(book: sideBook, panel: .debrief))),
            ("debrief-targets", AnyView(NavigationStack { DebriefTargets(center: center) }.readingAppearance()))
        ]
        #else
        let developerScreens: [(String, AnyView)] = []
        #endif
        let studio = Book(defaults: defaults)
        studio.display(story)
        studio.editor.pages[0].avatar = avatarPresets()[4]
        studio.screen = .settings
        studio.consent = true
        studio.applyCatalog(book.choices)
        studio.editor.pages[1].sections[0].body = "王都で最も古い石造りの門。夕暮れには鐘の音が響く。"
        let focus = studio.editor.pages[1]
        let expansion = ExpansionSource(world: studio.editor, story: story, mode: .focus(id: focus.id))
        let review = try expansion.preview(StoryFixtures.expansion(studio.editor))
        let attrLocal = LocalStory(subject: "attr-preview", root: root)
        let attrState = try await StoryFixtures.attributes(attrLocal)
        let attrBook = Book(defaults: defaults)
        attrBook.local = attrLocal
        attrBook.display(attrState)
        let attrWorld = try XCTUnwrap(attrState.world)
        let attrRecord = try await attrLocal.archive(attrState, turn: 1)
        let attrHistory = SharedHistory(local: attrLocal, story: attrState, book: attrBook)
        let bagLocal = LocalStory(subject: "bag-preview", root: root)
        let bagState = try await StoryFixtures.inventory(bagLocal)
        let bagBook = Book(defaults: defaults)
        bagBook.local = bagLocal
        bagBook.display(bagState)
        let bagWorld = try XCTUnwrap(bagState.world)
        let bag = try await bagLocal.inventory(bagState)
        let gift = try XCTUnwrap(bag.items.first { $0.name == "髪飾り" })
        let funds = try await bagLocal.attributes(bagState, through: bagState.turnCount)
        let purse = try XCTUnwrap(funds.first(where: \.isWallet))
        let reward = try await bagLocal.prepare(bagState, text: "依頼の報告をする。")
        let paid = try await bagLocal.finish(reward, stream: StoryStream(text: """
        受付で報酬を受け取り、白鹿亭の宿代を払った。
        【記録】
        {"at":"0042-04-01 17:00","summary":"宿に戻った。","entries":[],"rules":[],"attributes":[
          {"op":"pay","to":"\(purse.id)","amount":200,"note":"討伐依頼の報酬","evidence":"報酬を受け取り"},
          {"op":"pay","from":"\(purse.id)","amount":30,"note":"白鹿亭の宿代","evidence":"白鹿亭の宿代を払った"}],
          "recurring":[{"op":"schedule","page":"\(bagWorld.player)","public":true,"name":"白鹿亭の宿代","next":"0042-04-02 07:00","every":1,"unit":"day","until":"チェックアウトまで","action":{"kind":"add","item":"旅費","delta":-30}}]}
        """, completed: true))
        bagBook.display(paid)
        let paidHistory = try XCTUnwrap(SharedHistory(local: bagLocal, story: paid, book: bagBook))
        let balances = try await bagLocal.attributes(paid, through: paid.turnCount)
        let wallet = try XCTUnwrap(balances.first(where: \.isWallet))
        let entries = try await bagLocal.walletHistory(paid, wallet: wallet.id, through: paid.turnCount)
        XCTAssertEqual(entries.map(\.balance), [240, 270, 70, 100])
        XCTAssertEqual(Set(entries.map(\.id)).count, 4)
        let screens: [(String, AnyView)] = developerScreens + [
            ("dream-settings", AnyView(StoryPanel(book: bagBook, panel: .dreaming))),
            ("calendar-recurring", AnyView(JournalView(book: bagBook, local: bagLocal, path: [.calendar]))),
            ("attributes-recurring", AnyView(NavigationStack {
                WikiArticle(world: bagWorld, page: bagWorld.pages[0], memories: paidHistory) { _ in }
            }.readingAppearance())),
            ("bag-wallet", AnyView(NavigationStack {
                WalletHistory(wallet: wallet, history: paidHistory, clock: bagWorld.timeline)
            }.readingAppearance())),
            ("bag", AnyView(StoryPanel(book: bagBook, panel: .inventory))),
            ("bag-worn", AnyView(NavigationStack {
                InventoryView(history: paidHistory, world: bagWorld, editable: true, tab: .worn)
            }.readingAppearance())),
            ("bag-gift", AnyView(NavigationStack {
                ItemDetail(history: paidHistory, world: bagWorld, item: gift, slots: bag.slots, editable: true)
            }.readingAppearance())),
            ("bag-edit", AnyView(ItemCorrection(history: paidHistory, world: bagWorld, slots: bag.slots, draft: gift) {})),
            ("attributes", AnyView(NavigationStack {
                WikiArticle(world: attrWorld, page: attrWorld.pages[0], memories: attrHistory) { _ in }
            }.readingAppearance())),
            ("attributes-record", AnyView(WikiBrowser(book: attrBook, record: attrRecord, recordTurn: 1))),
            ("dice", AnyView(Form {
                DiceSettings(chance: .constant(.standard), display: .constant(.detail))
                Section("この場面の記録") {
                    DiceView(roll: DiceRoll(reason: "巡回中の上官に気づかれるか", dice: "1d100", outcomes: [
                        DiceOutcome(max: 20, result: "目撃される"), DiceOutcome(max: 40, result: "物音を聞かれる"),
                        DiceOutcome(max: 100, result: "気づかれない")], value: 32, result: "物音を聞かれる", table: nil), display: .detail)
                }
            })),
            ("draw-table", AnyView(Form {
                Section("ダイス判定") {
                    DiceView(roll: DiceRoll(reason: "森を抜ける途中で誰と出会うか", dice: "1d100", outcomes: [
                        DiceOutcome(max: 40, result: "特に何もない"), DiceOutcome(max: 98, result: "行商人"),
                        DiceOutcome(max: 100, result: "白い竜")], value: 52, result: "行商人",
                        table: DiceTable(name: "北の森の遭遇表", usage: "北の森を徒歩で通る時", created: false, change: nil)),
                        display: .detail)
                }
            })),
            ("expand-studio", AnyView(ScrollView {
                VStack(alignment: .leading, spacing: 20) { WorldStudio(book: studio) }.padding(20)
            }.background(Color.paper).readingAppearance())),
            ("expand", AnyView(ExpansionSheet(book: studio))),
            ("expand-focus", AnyView(ExpansionSheet(book: studio, target: focus))),
            ("expand-article", AnyView(NavigationStack {
                WikiArticle(world: studio.editor, page: focus, deepen: {}) { _ in }
            }.readingAppearance())),
            ("expand-pick", AnyView(ExpansionPicker(world: studio.editor, selected: .constant(focus)))),
            ("expand-review", AnyView(ExpansionSheet(book: studio, review: review))),
            ("expand-review-dark", AnyView(ExpansionSheet(book: studio, review: review))),
            ("interlude", AnyView(InterludeReader(book: sideBook, revision: sideState.revision, item: item))),
            ("interlude-dark", AnyView(InterludeReader(book: savedBook, revision: savedState.revision, item: savedItem))),
            ("interlude-scene", AnyView(StoryPage(book: sideBook, story: sideState, opening: try XCTUnwrap(sideState.opening))
                .background(Color.paper).readingAppearance())),
            ("calendar-interlude", AnyView(JournalView(book: sideBook, local: side, path: [.calendar]))),
            ("calendar", AnyView(calendarPage)),
            ("calendar-dark", AnyView(calendarPage)),
            ("calendar-advance", AnyView(JournalView(book: calendarBook, local: calendarLocal,
                                                   path: [.calendar, .advance("0042-04-17 07:00")]))),
            ("wait", AnyView(StoryPanel(book: waitBook, panel: .advance))),
            ("date", AnyView(StoryPanel(book: dateBook, panel: .advance))),
            ("advance", AnyView(transcript)),
            ("friend", AnyView(profile)),
            ("relations", AnyView(map)),
            ("relations-dark", AnyView(map)),
            ("relations-reverse", AnyView(reversed)),
            ("relations-picker", AnyView(RelationPicker(people: castWorld.people) { _ in })),
            ("relations-editor", AnyView(RelationEditor(people: castWorld.people, source: guardPage) { _, _, _ in })),
            ("moments", AnyView(historyList)),
            ("moments-dark", AnyView(historyList)),
            ("moment-scene", AnyView(NavigationStack { SharedScene(history: walk, turn: 2) }.readingAppearance())),
            ("default", AnyView(preview)),
            ("speaker", AnyView(passage)),
            ("speaker-dark", AnyView(passage)),
            ("speaker-large-dark", AnyView(passage)),
            ("narration", AnyView(StoryPanel(book: book, panel: .narration))),
            ("narration-dark", AnyView(StoryPanel(book: journalBook, panel: .narration))),
            ("alignment-dark", AnyView(alignment)),
            ("journal", AnyView(JournalView(book: journalBook, local: journalLocal, tab: .threads))),
            ("journal-pins", AnyView(JournalView(book: journalBook, local: journalLocal, tab: .pins))),
            ("subtle", AnyView(preview)),
            ("subtle-dark", AnyView(preview)),
            ("standard", AnyView(preview)),
            ("cheeks", AnyView(AvatarEditor(parts: avatarPresets()[0], showCheeks: true) { _ in })),
            ("mob-cheeks", AnyView(AvatarEditor(parts: boy.parts, mobName: boy.name, showCheeks: true) { _ in })),
            ("photo-crop", AnyView(PortraitImport(image: imported) { _ in })),
            ("photo-page", AnyView(article)),
            ("photo-editor", AnyView(editor)),
            ("photo-prompt", AnyView(PortraitPromptSheet(page: person))),
            ("mobs", AnyView(AvatarEditor(parts: mobWorld.mobs[0].parts, mobName: "ゴブリンA") { _ in })),
            ("mob-roster", AnyView(NavigationStack { MobRoster(book: mobBook) }.readingAppearance())),
            ("goblins", AnyView(mobDialogue)),
            ("goblins-dark", AnyView(mobDialogue.readingAppearance())),
            ("portrait", AnyView(AvatarEditor(parts: avatarPresets()[0]) { _ in })),
            ("dialogue", AnyView(Dialogue(text: AttributedString(lines), cast: cast).padding(20).background(Color.paper))),
            ("performance", AnyView(StoryPanel(book: book, panel: .performance))),
            ("rewrite", AnyView(StoryPanel(book: book, panel: .rewrite))),
            ("diagnostics", AnyView(NavigationStack { GenerationDiagnostics(trace: trace) }.readingAppearance())),
            ("outgoing", AnyView(transcript)),
            ("settings", AnyView(settings)),
            ("settings-dark", AnyView(settings)),
            ("reading-opening", AnyView(openingPage)),
            ("reading", AnyView(transcript)),
            ("reading-dark", AnyView(transcript)),
            ("index-dark", AnyView(WikiBrowser(book: book))),
            ("progress", AnyView(GenerationProgress(book: book).tint(.pine).background(Color.paper))),
            ("history", AnyView(JournalView(book: trailBook, local: trailDB))),
            ("branch-scene", AnyView(JournalView(book: trailBook, local: trailDB, path: [.scene(1)]))),
            ("branch", AnyView(JournalView(book: trailBook, local: trailDB, path: [.scene(1), .branch(1)]))),
            ("branch-opening-dark", AnyView(JournalView(book: trailBook, local: trailDB, path: [.scene(0), .branch(0)]))),
            ("branch-library", AnyView(StoryPanel(book: branchBook, panel: .library))),
            ("history-dark", AnyView(JournalView(book: trailBook, local: trailDB))),
            ("history-search", AnyView(JournalView(book: trailBook, local: trailDB, history: HistoryFeed(query: "鐘が三度")))),
            ("record", AnyView(JournalView(book: journalBook, local: journalLocal, path: [.record(journalState.turnCount)]))),
            ("index", AnyView(WikiBrowser(book: book))),
            ("archive", AnyView(WikiBrowser(book: book, record: SceneRecord(before: before, after: world, roll: nil)))),
            ("time", AnyView(TimelineEditor(timeline: .constant(world.timeline)))),
            ("article", AnyView(NavigationStack { WikiArticle(world: world, page: world.pages[0]) { _ in } }.tint(.pine))),
            ("editor", AnyView(WikiEditor(book: book, page: world.pages[0]) { _ in }))
        ]
        for (name, screen) in screens {
            prepare(name, book: book, exchangeWorld: exchangeWorld)
            configureDisplay(name, defaults: defaults)
            try await capture(name, screen: screen, defaults: defaults, window: window, book: book)
        }
    }

    @MainActor private func prepare(_ name: String, book: Book, exchangeWorld: World) {
        book.draft = name == "performance" ? "「もちろん信じてるよ」\n小さく笑う。\n（手紙のことは黙っていよう）" : "門のすき間から外をうかがう。"
        if name == "advance" { book.draft = "【3日間】宿で旅の支度をする。" }
        book.direction = ["performance", "reading"].contains(name) ? "二人の沈黙を丁寧に描いて。" : ""
        book.rewriteDirection = "足音が聞こえるところで止めて。"
        book.buildingWorld = name == "progress"
        book.generating = book.buildingWorld
        book.detail = .deep
        book.stage = book.buildingWorld ? "世界を作っています" : ""
        book.pageCount = book.buildingWorld ? 5 : 0
        book.worldUnits = book.detail.progressUnits(pages: book.pageCount)
        if name == "outgoing" {
            book.beginInput(.turn)
            book.pendingCast = SceneCast(exchangeWorld)
            book.pending = "霧の向こうから、鈴の音が聞こえる。\nルカ「待って。あの音は、もしかして"
        } else {
            book.endInput(committed: false)
        }
    }

    private func configureDisplay(_ name: String, defaults: UserDefaults) {
        let dark = name.hasSuffix("-dark")
        let subtle = name.hasPrefix("subtle")
        if subtle || name == "standard" {
            defaults.set(subtle, forKey: DisplayKey.subtleLinks)
            defaults.set(!subtle, forKey: DisplayKey.speakerNames)
            defaults.set(!subtle, forKey: DisplayKey.playerPortrait)
            defaults.set((subtle ? (dark ? PortraitSize.large : .small) : .standard).rawValue, forKey: DisplayKey.portraitSize)
        } else {
            for key in [DisplayKey.subtleLinks, DisplayKey.speakerNames, DisplayKey.playerPortrait, DisplayKey.portraitSize] {
                defaults.removeObject(forKey: key)
            }
        }
        if name == "alignment-dark" { defaults.set(PortraitSize.small.rawValue, forKey: DisplayKey.portraitSize) }
        defaults.set((dark ? ReadingTheme.dark : .light).rawValue, forKey: DisplayKey.theme)
        if name.hasPrefix("speaker") {
            let large = name.contains("large")
            defaults.set((large ? PortraitSize.large : .standard).rawValue, forKey: DisplayKey.portraitSize)
            defaults.set((large ? ReadingSize.large : .standard).rawValue, forKey: DisplayKey.size)
            defaults.set(ReadingGap.standard.rawValue, forKey: DisplayKey.gap)
        } else {
            defaults.set((dark ? ReadingSize.extra : .standard).rawValue, forKey: DisplayKey.size)
            defaults.set((dark ? ReadingGap.wide : .standard).rawValue, forKey: DisplayKey.gap)
        }
    }

    @MainActor private func mapScreen(_ world: World, history: SharedHistory, routes: [WikiRoute]) -> some View {
        NavigationStack(path: .constant(routes)) {
            Color.paper
                .wikiDestinations(world: world, memories: history, path: .constant(routes)) { page in
                    WikiArticle(world: world, page: page, memories: history) { _ in }
                }
        }.readingAppearance()
    }

    @MainActor private func capture(_ name: String, screen: AnyView, defaults: UserDefaults,
                                    window: UIWindow, book: Book) async throws {
        let host = UIHostingController(rootView: screen.defaultAppStorage(defaults).frame(width: 375, height: 667))
        window.rootViewController = host
        window.isHidden = false
        let view = try XCTUnwrap(host.view)
        view.layoutIfNeeded()
        await Task.yield()
        // Wait for asynchronous page loads and portrait rendering before capturing the fixture.
        let pages = ["wait", "date", "advance", "friend", "moments", "moment-scene", "diagnostics", "time",
                     "outgoing", "history", "history-dark", "history-search", "record", "performance", "rewrite"]
        let faces = ["standard", "default", "alignment-dark", "journal", "journal-pins", "mobs", "mob-roster",
                     "goblins", "goblins-dark", "portrait", "dialogue", "index", "article", "editor"]
        if name.hasPrefix("branch") || name.hasPrefix("interlude") || name.hasPrefix("calendar")
            || name.hasPrefix("attributes") || name.hasPrefix("bag") || pages.contains(name) {
            try await Task.sleep(for: .milliseconds(400))
        }
        if name.hasPrefix("relations") || name.hasPrefix("expand") || name.hasPrefix("speaker") || name.hasPrefix("subtle") || name.hasSuffix("cheeks")
            || name.hasPrefix("photo-") || faces.contains(name) {
            try await Task.sleep(for: .milliseconds(650))
        }
        if name.hasPrefix("narration") || name.hasPrefix("settings") || name.hasPrefix("reading") || name.hasSuffix("-dark") {
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(book.draft, "門のすき間から外をうかがう。")
        }
        try saveSnapshot(name, view: view)
    }

    @MainActor private func saveSnapshot(_ name: String, view: UIView) throws {
        // SwiftUI centers this fixed-size fixture inside the safe area.
        let area = view.safeAreaLayoutGuide.layoutFrame
        let rect = CGRect(x: area.midX - 187.5, y: area.midY - 333.5, width: 375, height: 667)
        let image = UIGraphicsImageRenderer(size: rect.size).image { context in
            context.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData())
        try data.write(to: URL.cachesDirectory.appending(path: "wiki-\(name).png"))
        // SwiftUI may render without UIKit child views. Verify visible contrast
        // within the page body, excluding navigation chrome and the window.
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 150, height: 260,
            bitsPerComponent: 8, bytesPerRow: 150, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        pixels.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: 150, height: 260))
        let ptr = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
        let body = UnsafeBufferPointer(start: ptr.advanced(by: 150 * 40), count: 150 * 180)
        XCTAssertGreaterThan(Int(body.max() ?? 0) - Int(body.min() ?? 0), 35, "\(name) has no visible content")
    }
}
