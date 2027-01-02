import SwiftUI

enum DreamFrequency: String, CaseIterable {
    case manual, relaxed, standard, frequent

    var mode: DreamMode {
        switch self {
        case .manual: .manual
        case .relaxed: .relaxed
        case .standard: .standard
        case .frequent: .frequent
        }
    }

    var label: String {
        switch self {
        case .manual: "手動のみ"
        case .relaxed: "控えめ"
        case .standard: "標準"
        case .frequent: "こまめ"
        }
    }

    var detail: String {
        switch self {
        case .manual: "「今すぐ構想する」を押したときだけ実行します。"
        case .relaxed: "10ターン以降の節目に実行します。節目がなくても30ターンで実行します。"
        case .standard: "5ターン以降の節目に実行します。節目がなくても15ターンで実行します。"
        case .frequent: "3ターン以降の節目に実行します。節目がなくても8ターンで実行します。"
        }
    }
}

// Planning never owns Book.busy, the foreground stream, trace or retry draft.
@MainActor
final class Dreaming: ObservableObject {
    @Published private(set) var frequency: DreamFrequency = .manual
    @Published private(set) var visible = true
    @Published private(set) var active = false
    @Published private(set) var status = ""
    private var key = ""
    private var defaults = UserDefaults.standard
    private var token = UUID()
    private var job: Task<Void, Never>?

    func bind(_ local: LocalStory?, defaults: UserDefaults) {
        cancel()
        self.defaults = defaults
        key = local.map { "dreaming." + $0.accountKey } ?? ""
        frequency = DreamFrequency(rawValue: defaults.string(forKey: key) ?? "") ?? .manual
        visible = !defaults.bool(forKey: key + ".hidden")
    }

    func choose(_ value: DreamFrequency) {
        guard value != frequency else { return }
        cancel()
        frequency = value
        defaults.set(value.rawValue, forKey: key)
    }

    func show(_ value: Bool) {
        visible = value
        defaults.set(!value, forKey: key + ".hidden")
    }

    func cancel() {
        token = UUID()
        job?.cancel()
        job = nil
        active = false
        status = ""
    }

    @discardableResult
    func start(_ story: StorySnapshot, local: LocalStory, manual: Bool,
               generate: @escaping @MainActor (Generation) async throws -> StoryStream) -> Task<Void, Never>? {
        guard job == nil, manual || frequency != .manual else { return nil }
        let mode = manual ? DreamMode.manual : frequency.mode
        let epoch = token
        status = ""
        let work = Task(priority: .utility) {
            defer {
                if token == epoch {
                    active = false
                    job = nil
                }
            }
            do {
                guard let plan = try await local.dream(story, mode: mode) else {
                    if manual && token == epoch { status = "この場面ではすでに構想しました。" }
                    return
                }
                try Task.checkCancellation()
                active = true
                let response = try await generate(plan.request())
                try Task.checkCancellation()
                try await local.finishDream(plan, stream: response)
                if token == epoch { status = "構想を終えました。次の場面から参照します。" }
            } catch {
                guard token == epoch, !Task.isCancelled else { return }
                status = "構想を保存できませんでした。本編はそのまま続けられます。"
            }
        }
        job = work
        return work
    }
}

extension Book {
    func startDream(manual: Bool) {
        guard consent, !model.isEmpty, let local, let story, story.opening != nil,
              !manual || canGenerate else { return }
        let chosen = model
        dreams.start(story, local: local, manual: manual) { [weak self] request in
            guard let self, self.consent else { throw CancellationError() }
            let session = try await self.session()
            try Task.checkCancellation()
            let payload = Service.Payload(model: chosen, request: request)
            let (stream, _) = try await Service.generate(session, payload: payload) { _, _ in }
            // A turn already underway keeps its original material. If it
            // commits, updateStory cancels this job. If abandoned we can save.
            while self.outgoing != nil {
                try await Task.sleep(for: .milliseconds(150))
            }
            return stream
        }
    }
}

struct DreamIndicator: View {
    @ObservedObject var dreams: Dreaming
    var body: some View {
        if dreams.visible && dreams.active {
            Label("構想中…", systemImage: "moon.stars").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct DreamSettings: View {
    @ObservedObject var book: Book
    @ObservedObject var dreams: Dreaming

    var body: some View {
        Form {
            Section {
                Label("物語の先を考える", systemImage: "moon.stars")
                    .font(.headline).foregroundStyle(Color.pine)
                Text("語り手が以前の出会いや約束を振り返り、今後の展開や伏線を考えます。構想中もそのまま遊べます。")
                Text("構想のたびに設定や過去の場面、非公開の記録をOpenAIに送り、追加でChatGPTの利用枠を使います。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Picker("実行頻度", selection: Binding(get: { dreams.frequency }, set: dreams.choose)) {
                    ForEach(DreamFrequency.allCases, id: \.self) { item in
                        Text(item.label).tag(item)
                    }
                }
                Toggle("本編に「構想中」を表示", isOn: Binding(get: { dreams.visible }, set: dreams.show))
            } footer: {
                Text(dreams.frequency.detail)
            }
            Section {
                if dreams.active {
                    Button("構想を中止", systemImage: "stop.circle", role: .cancel) { dreams.cancel() }
                } else {
                    Button("今すぐ構想する", systemImage: "moon.stars") { book.startDream(manual: true) }
                        .disabled(!book.canGenerate || !book.reading)
                }
            } footer: {
                if !book.reading {
                    Text("物語を始めると手動で構想できます。")
                } else if !dreams.status.isEmpty {
                    Text(dreams.status)
                } else {
                    Text("構想だけではターンや作中の時間は進みません。")
                }
            }
        }
        .navigationTitle("構想ターン")
    }
}
