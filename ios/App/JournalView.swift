import SwiftUI

enum JournalTab: String, CaseIterable {
    case history = "履歴", threads = "約束・手がかり", pins = "ピン留め"
}

extension JournalStatus {
    var label: String {
        switch self {
        case .open: "未解決"
        case .resolved: "解決済み"
        case .cancelled: "取り消し"
        }
    }
}

extension JournalKind {
    var label: String { self == .promise ? "約束" : "手がかり" }
    var symbol: String { self == .promise ? "hand.raised" : "magnifyingglass" }
}

extension StoryJournal {
    var latest: [JournalStep] { latest(through: .max) }

    func latest(through turn: UInt32) -> [JournalStep] {
        var seen = Set<String>()
        return steps.reversed().filter { $0.turn <= turn && seen.insert($0.thread).inserted }
    }

    func contains(_ pin: ScenePin) -> Bool {
        pins.contains { $0.turn == pin.turn && $0.line == pin.line }
    }
}

private struct StepDraft: Identifiable {
    let id = UUID()
    let index: Int?
    var step: JournalStep

    init(turn: UInt32, from previous: JournalStep? = nil, index: Int? = nil) {
        self.index = index
        step = previous ?? JournalStep(thread: UUID().uuidString, turn: turn, kind: .promise,
                                       title: "", partner: "", deadline: "", note: "", status: .open)
        step.turn = turn
        if index == nil { step.note = "" }
    }
}

enum JournalRoute: Hashable {
    case branch(UInt32)
    case calendar
    case advance(String)
    case record(UInt32)
    case pin(UInt32)
    case timeline(String)
    case scene(UInt32)
}

struct JournalView: View {
    @ObservedObject var book: Book
    let local: LocalStory
    @State var path: [JournalRoute] = []
    @State var tab = JournalTab.history
    @State var history = HistoryFeed()
    @State private var resolved = false
    @State private var journal = StoryJournal(pins: [], steps: [])
    @State private var revision: String?
    @State private var edit: StepDraft?
    @State private var saving = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    private var turn: UInt32 { book.story?.turnCount ?? 0 }
    private var entries: [JournalStep] {
        journal.latest.filter { ($0.status != .open) == resolved }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Picker("軌跡の表示", selection: $tab) {
                    ForEach(JournalTab.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(value)
                    }
                }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
                if revision == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if tab == .history, let story = book.story {
                    HistoryView(local: local, story: story, feed: $history)
                } else {
                    List {
                        if tab == .pins { pins }
                        else { threads }
                    }.scrollContentBackground(.hidden)
                }
            }
            .background(Color.paper)
            .navigationTitle("軌跡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
                if book.story?.world?.timeline.at.isEmpty == false {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink(value: JournalRoute.calendar) {
                            Label("作中カレンダー", systemImage: "calendar")
                        }
                    }
                }
            }
            .navigationDestination(for: JournalRoute.self) { route in
                switch route {
                case .calendar:
                    if let state = book.story, let clock = state.world?.timeline {
                        StoryCalendar(book: book, local: local, revision: state.revision, clock: clock)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("閉じる") { dismiss() }
                                }
                            }
                    }
                case .advance(let at):
                    if let clock = book.story?.world?.timeline {
                        TimeAdvance(book: book, clock: clock, target: at) { dismiss() }
                    }
                case .record(let turn):
                    record(turn)
                case .pin(let turn):
                    PinPicker(book: book, local: local, turn: turn, journal: $journal, change: toggle)
                case .timeline(let id):
                    timeline(id)
                case .scene(let turn):
                    if let story = book.story {
                        SceneReader(book: book, local: local, story: story, turn: turn)
                    }
                case .branch(let turn):
                    if let story = book.story {
                        BranchView(book: book, local: local, story: story, turn: turn)
                    }
                }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .overlay { if saving { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .sheet(item: $edit) { draft in
            StepEditor(draft: draft, saving: saving, error: error, apply: apply)
        }
        .alert("軌跡を更新できませんでした", isPresented: Binding(
            get: { edit == nil && !error.isEmpty }, set: { if !$0 { error = "" } }
        )) { Button("閉じる") { if revision == nil { dismiss() } } } message: { Text(error) }
        .task {
            guard let state = book.story else { return }
            do {
                journal = try await local.journal(state)
                revision = state.revision
            } catch { self.error = "読み込みに失敗しました。もう一度開いてください。" }
        }
        .readingAppearance()
    }

    private func record(_ turn: UInt32) -> some View {
        let previous = journal.latest(through: turn)
        return List {
            if revision == nil { ProgressView() }
            else {
                Section {
                    pinLink(turn)
                    addButton(turn)
                } footer: {
                    Text("この場面に紐づけて記録します。軌跡は世界ごとに保存されます。")
                }
                if !previous.isEmpty {
                    Section("追記・解決する記録を選択") {
                        ForEach(previous, id: \.thread) { step in
                            Button { edit = StepDraft(turn: turn, from: step) } label: {
                                StepSummary(step: step).foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("\(turnLabel(turn))から記録").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
        }
    }

    private func pinLink(_ turn: UInt32) -> some View {
        NavigationLink(value: JournalRoute.pin(turn)) {
            Label("場面・台詞をピン留め", systemImage: "pin")
        }
    }

    private func addButton(_ turn: UInt32) -> some View {
        Button { edit = StepDraft(turn: turn) } label: {
            Label("約束・手がかりを追加", systemImage: "plus")
        }
    }

    @ViewBuilder private var threads: some View {
        Section {
            addButton(turn)
        } header: { Text("\(turnLabel(turn))から記録") }
        Section {
            Picker("状態", selection: $resolved) {
                Text("未解決").tag(false)
                Text("解決済み").tag(true)
            }.pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if entries.isEmpty {
                Text(!resolved ? "未解決の記録はありません。" : "解決・取り消しの記録はありません。")
                    .foregroundStyle(.secondary)
            }
            ForEach(entries, id: \.thread) { step in
                NavigationLink(value: JournalRoute.timeline(step.thread)) {
                    StepSummary(step: step)
                }
            }
        } footer: {
            Text("自分で残した記録だけが表示されます。このメモはAIに送信しません。")
        }
    }

    @ViewBuilder private var pins: some View {
        Section { pinLink(turn) } header: { Text("\(turnLabel(turn))から記録") }
        Section {
            if journal.pins.isEmpty { Text("まだピン留めしていません。").foregroundStyle(.secondary) }
            ForEach(journal.pins.reversed(), id: \.self) { pin in
                VStack(alignment: .leading, spacing: 10) {
                    NavigationLink(value: JournalRoute.scene(pin.turn)) {
                        Label("\(turnLabel(pin.turn)) の原文", systemImage: "book")
                    }
                    Text(pin.excerpt).font(.callout).lineSpacing(4)
                    Button("ピンを外す", systemImage: "pin.slash") { toggle(pin) }
                        .buttonStyle(.borderless).font(.callout)
                }.padding(.vertical, 5)
            }
        } header: {
            Text("AIに優先して渡す原文　\(journal.pins.count) / 6")
        } footer: {
            Text("本編の生成時にこの抜粋を過去の出来事として送ります。ピンを外した後も通常の履歴検索には残ります。")
        }
    }

    private func timeline(_ id: String) -> some View {
        let indices = journal.steps.indices.filter { journal.steps[$0].thread == id }
        return List {
            if !indices.isEmpty {
                Section {
                    Button {
                        if let last = indices.last { edit = StepDraft(turn: turn, from: journal.steps[last]) }
                    } label: {
                        Label("\(turnLabel(turn)) から追記・解決", systemImage: "plus.circle")
                    }
                } footer: {
                    Text("以前の記録を残して期限や状態を更新できます。別の場面から追記するには履歴でその場面を開きます。")
                }
            } else { Text("この記録は削除されました。") }
            ForEach(indices, id: \.self) { index in
                let step = journal.steps[index]
                Section {
                    StepSummary(step: step)
                    NavigationLink("この場面の原文を読む", value: JournalRoute.scene(step.turn))
                    Button("記録を編集") { edit = StepDraft(turn: step.turn, from: step, index: index) }
                } header: { Text("\(index == indices.first ? "発端" : "続報")　\(turnLabel(step.turn))") }
            }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("記録の経過").navigationBarTitleDisplayMode(.inline)
    }

    private func apply(_ draft: StepDraft, delete: Bool) {
        var next = journal
        if let i = draft.index {
            if delete { next.steps.remove(at: i) } else { next.steps[i] = draft.step }
        } else { next.steps.append(draft.step) }
        let latest = next.steps.filter { $0.thread == draft.step.thread }.sorted { $0.turn < $1.turn }.last
        save(next, threadStatus: latest?.status)
    }

    private func toggle(_ pin: ScenePin) {
        var next = journal
        if next.contains(pin) { next.pins.removeAll { $0.turn == pin.turn && $0.line == pin.line } }
        else { next.pins.append(pin) }
        save(next)
    }

    private func save(_ value: StoryJournal, threadStatus: JournalStatus? = nil) {
        guard !saving else { return }
        guard let state = book.story, state.revision == revision else {
            error = "物語が変更されました。軌跡を開き直してください。"
            return
        }
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                let saved = try await local.saveJournal(state, journal: value)
                book.updateStory(saved, preserveEditor: true)
                revision = saved.revision
                journal = value
                journal.steps.sort { $0.turn < $1.turn }
                if let threadStatus { resolved = threadStatus != .open }
                edit = nil
            } catch { self.error = "保存できませんでした。内容を確認してもう一度お試しください。" }
        }
    }
}

private struct StepSummary: View {
    let step: JournalStep

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(step.kind.label, systemImage: step.kind.symbol)
                Text(step.status.label)
                Spacer()
                Text(turnLabel(step.turn))
            }.font(.caption).foregroundStyle(Color.pine)
            Text(step.title).font(.headline)
            if !step.partner.isEmpty { Text("相手　" + step.partner) }
            if !step.deadline.isEmpty { Text("期限　" + step.deadline) }
            if !step.note.isEmpty { Text(step.note).foregroundStyle(.secondary) }
        }.font(.callout).padding(.vertical, 4)
    }
}

private struct PinPicker: View {
    @ObservedObject var book: Book
    let local: LocalStory
    let turn: UInt32
    @Binding var journal: StoryJournal
    let change: (ScenePin) -> Void
    @State private var choices: [ScenePin] = []
    @State private var failed = false

    var body: some View {
        List {
            Section {
                Text("ピン留め　\(journal.pins.count) / 6").font(.headline)
                Text("次の本編生成から、選んだ抜粋をAIに優先して送ります。場面全体も1件につき原文400字まで。省略部分は「…」で表示します。")
                    .font(.callout).foregroundStyle(.secondary)
                if journal.pins.count >= 6 {
                    Text("新しく追加するには、先にピンを外してください。").font(.footnote).foregroundStyle(Color.pine)
                }
            }
            if failed { Text("場面を読み込めませんでした。") }
            else if choices.isEmpty { ProgressView() }
            ForEach(choices, id: \.self) { pin in
                let selected = journal.contains(pin)
                Section {
                    Button { change(pin) } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(pin.excerpt).multilineTextAlignment(.leading).foregroundStyle(.primary)
                            Label(selected ? "ピンを外す" : "ピン留め", systemImage: selected ? "pin.slash" : "pin")
                                .font(.subheadline.bold())
                        }.padding(.vertical, 4)
                    }.disabled(!selected && journal.pins.count >= 6)
                } header: {
                    Text(pin.line == nil ? "場面全体" : pin.line == 0 ? "自分の入力" : "本文から")
                }
            }
        }
        .navigationTitle(turnLabel(turn)).navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(Color.paper)
        .task(id: turn) {
            guard let story = book.story else { return }
            do { choices = try await local.pinChoices(story, turn: turn) }
            catch { failed = true }
        }
    }
}

private struct StepEditor: View {
    @State var draft: StepDraft
    let saving: Bool
    let error: String
    let apply: (StepDraft, Bool) -> Void
    @State private var confirm = false
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool {
        let step = draft.step
        return !step.title.trimmed.isEmpty && [step.title, step.partner, step.deadline].allSatisfy { $0.unicodeScalars.count <= 80 }
            && step.note.unicodeScalars.count <= 500
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("種類", selection: $draft.step.kind) {
                        Text("約束").tag(JournalKind.promise)
                        Text("手がかり").tag(JournalKind.clue)
                    }.pickerStyle(.segmented)
                    TextField("件名（例　鍵を返す）", text: $draft.step.title)
                    TextField("相手（任意）", text: $draft.step.partner)
                    TextField("期限（任意）", text: $draft.step.deadline)
                } header: { Text(turnLabel(draft.step.turn)) }
                  footer: { Text("件名・相手・期限は各80字まで。期限に「42年4月3日」や「0042-04-03 18:00」のように年月日を書くと、未解決の間は作中カレンダーに表示されます。") }
                Section {
                    Picker("状態", selection: $draft.step.status) {
                        ForEach([JournalStatus.open, .resolved, .cancelled], id: \.self) { status in
                            Text(status.label).tag(status)
                        }
                    }
                    TextField("経緯や気づいたこと", text: $draft.step.note, axis: .vertical)
                        .lineLimit(3...9)
                } footer: { Text("このメモはAIには送りません。\(draft.step.note.unicodeScalars.count) / 500") }
                if !error.isEmpty { Text(error).foregroundStyle(Color.warningText) }
                if draft.index != nil {
                    Button("この記録を削除", role: .destructive) { confirm = true }
                }
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle(draft.index == nil ? "軌跡に残す" : "記録を編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        draft.step.title = draft.step.title.trimmed
                        apply(draft, false)
                    }.disabled(!valid)
                }
            }
            .confirmationDialog("この記録だけを削除しますか？ 原文は残ります。", isPresented: $confirm, titleVisibility: .visible) {
                Button("削除する", role: .destructive) { apply(draft, true) }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .readingAppearance()
    }
}
