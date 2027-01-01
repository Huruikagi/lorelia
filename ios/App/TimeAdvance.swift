import SwiftUI

// The builder and hand-typed commands use the same story calendar in Rust.
struct AdvanceDraft {
    enum Mode: String, CaseIterable {
        case morning = "翌朝", duration = "期間", date = "日時", season = "季節", event = "出来事"
    }

    var mode: Mode = .morning
    static let seasons = ["春", "夏", "秋", "冬"]
    var season = "春"
    var event = ""
    var amount = "3"
    var unit = "日間"
    var year: String
    var month: String
    var day: String
    var hour: String
    var minute: String
    var activity: String

    init(clock: Timeline, draft: String, target: String? = nil) {
        let command = timeCommand(at: clock.at, text: draft)
        let tomorrow = timeCommand(at: clock.at, text: "【翌朝まで】")?.target
        let seed = target ?? command?.target ?? tomorrow ?? clock.at
        year = String(seed.prefix(4).drop(while: { $0 == "0" }))
        month = String(seed.dropFirst(5).prefix(2))
        day = String(seed.dropFirst(8).prefix(2))
        hour = String(seed.dropFirst(11).prefix(2))
        minute = String(seed.suffix(2))
        activity = command?.activity ?? draft
        if target != nil { mode = .date; return }
        guard let label = command?.label else { return }
        if let condition = command?.condition {
            mode = .event
            event = condition
        } else if let name = Self.seasons.first(where: { label == $0 || label == $0 + "まで" }) {
            mode = .season
            season = name
        } else if let unit = ["日間", "時間", "分"].first(where: { label.hasSuffix($0) }) {
            mode = .duration
            self.unit = unit
            amount = String(label.dropLast(unit.count))
        } else if !["翌朝", "翌朝まで", "明朝", "明朝まで", "明日の朝", "明日の朝まで"].contains(label) {
            mode = .date
        }
    }

    var cue: String {
        switch mode {
        case .morning: "【翌朝まで】"
        case .duration: "【\(amount)\(unit)】"
        case .date: "【\(year)年\(month)月\(day)日 \(hour):\(minute)まで】"
        case .season: "【\(season)まで】"
        case .event: "【\(event.trimmed.hasSuffix("まで") ? event.trimmed : event.trimmed + "まで")】"
        }
    }

    var text: String { cue + activity }
}

struct AdvancePreview: View {
    let clock: Timeline
    let command: TimeCommand

    var body: some View {
        if let target = command.target {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(clock.date(clock.at))
                    Image(systemName: "arrow.right")
                    Text(clock.date(target)).bold()
                }.fixedSize()
                VStack(alignment: .leading, spacing: 3) {
                    Text("現在　\(clock.date(clock.at))")
                    Text("希望　\(clock.date(target))").bold()
                }
            }.monospacedDigit()
        } else if command.condition != nil {
            Text("\(clock.date(clock.at)) → 出来事を待つ（時刻は未定）")
        } else {
            Text("時間指定を確認してください。例　【3日間】、【仲間が帰るまで】")
                .foregroundStyle(Color.warningText)
        }
    }
}

struct TimeAdvance: View {
    @ObservedObject var book: Book
    let clock: Timeline
    @State private var plan: AdvanceDraft

    private let onApply: (() -> Void)?

    init(book: Book, clock: Timeline, target: String? = nil, onApply: (() -> Void)? = nil) {
        self.book = book
        self.clock = clock
        self.onApply = onApply
        _plan = State(initialValue: AdvanceDraft(clock: clock, draft: book.draft, target: target))
    }

    private var command: TimeCommand? { timeCommand(at: clock.at, text: plan.text) }
    private var valid: Bool {
        guard let command, plan.text.count <= 2000 else { return false }
        if plan.mode == .event {
            return command.condition != nil && !plan.event.contains(where: { "【】".contains($0) })
        }
        return command.target != nil
    }

    private func digits(_ label: String, _ value: Binding<String>, limit: Int = 2) -> some View {
        TextField(label, text: Binding(get: { value.wrappedValue }, set: { raw in
            value.wrappedValue = raw.compactMap { $0.wholeNumberValue }.filter { $0 < 10 }
                .prefix(limit).map(String.init).joined()
        }))
        .accessibilityLabel(label).keyboardType(.numberPad).multilineTextAlignment(.center)
        .monospacedDigit().textFieldStyle(.roundedBorder)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("現在", value: clock.date(clock.at)).monospacedDigit()
                LabeledContent("希望") {
                    if let target = command?.target, plan.mode != .event {
                        Text(clock.date(target)).monospacedDigit().bold().foregroundStyle(Color.pine)
                    } else if plan.mode == .event {
                        Text("出来事まで待つ").bold().foregroundStyle(Color.pine)
                    } else {
                        Text("未来の日時を指定してください").foregroundStyle(Color.warningText)
                    }
                }
            } footer: {
                Text("途中であなたの判断が必要になったら、その場面で止まります。")
            }
            Section("いつまで進める？") {
                Picker("指定方法", selection: $plan.mode) {
                    ForEach(AdvanceDraft.Mode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }.pickerStyle(.segmented)
                switch plan.mode {
                case .morning: Text("翌日の朝7時まで").foregroundStyle(.secondary)
                case .season:
                    Picker("季節", selection: $plan.season) {
                        ForEach(AdvanceDraft.seasons, id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                case .event:
                    TextField("例　リゼが帰ってくるまで", text: $plan.event, axis: .vertical)
                        .lineLimit(1...3)
                    Text("予定や移動にかかる時間からAIが時刻を見積もります。起きる見込みがなければ、待ち続けるか選べます。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !plan.event.isEmpty && !valid && plan.text.count <= 2000 {
                        Text("待ちたい出来事を括弧なしで118字以内で入力してください。").font(.caption).foregroundStyle(Color.warningText)
                    }
                case .duration:
                    HStack {
                        digits("期間", $plan.amount, limit: 7).frame(maxWidth: 110)
                        Picker("単位", selection: $plan.unit) {
                            ForEach(["分", "時間", "日間"], id: \.self) { Text($0) }
                        }.pickerStyle(.segmented)
                    }
                case .date:
                    HStack(spacing: 5) {
                        digits("年", $plan.year, limit: 4).frame(minWidth: 70)
                        Text("年")
                        digits("月", $plan.month)
                        Text("月")
                        digits("日", $plan.day)
                        Text("日")
                    }
                    HStack {
                        digits("時", $plan.hour)
                        Text("時")
                        digits("分", $plan.minute)
                        Text("分")
                    }
                }
            }
            Section {
                TextField("宿で休みながら、旅の支度をする", text: $plan.activity, axis: .vertical)
                    .lineLimit(2...6)
            } header: {
                Text("過ごし方（任意）")
            } footer: {
                if plan.text.count > 2000 {
                    Text("時間指定を含めて2,000字以内で入力してください。").foregroundStyle(Color.warningText)
                } else if valid {
                    Text("入力欄の先頭に \(plan.cue) を付けます。送信するまで物語は進みません。")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("時間を進める").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("反映") {
                    book.draft = plan.text
                    if let onApply { onApply() } else { book.panel = nil }
                }.disabled(!valid).accessibilityLabel("入力欄に反映")
            }
        }
    }
}
