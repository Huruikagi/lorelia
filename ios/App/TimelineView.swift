import SwiftUI

extension Timeline {
    static let blank = Timeline(at: "", era: "", summary: "", rules: [])
    func date(_ value: String) -> String { storyDate(value: value, era: era) }
    var valid: Bool { validTimeline(timeline: self) }
}

struct TimelineSummary: View {
    let timeline: Timeline

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(timeline.at.isEmpty ? "日時は未設定" : timeline.date(timeline.at), systemImage: "clock")
                .font(.headline.monospacedDigit()).foregroundStyle(Color.pine)
            if !timeline.summary.isEmpty { Text(timeline.summary).lineSpacing(5) }
            if !timeline.rules.isEmpty {
                Divider()
                Text("現在のルール").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(activeRules(timeline: timeline), id: \.topic) { rule in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rule.topic).font(.subheadline.bold())
                        Text(rule.text).font(.callout)
                    }
                }
                DisclosureGroup("変更の予定と履歴") {
                    let rules = timeline.rules.sorted { $0.starts < $1.starts }
                    ForEach(rules.indices, id: \.self) { i in
                        let rule = rules[i]
                        VStack(alignment: .leading, spacing: 6) {
                            Text(rule.topic).bold()
                            Label("決定　" + timeline.date(rule.decided), systemImage: "checkmark.circle")
                            Label((rule.starts > timeline.at ? "予定　" : "適用　") + timeline.date(rule.starts), systemImage: "calendar")
                            Text(rule.previous + " → " + rule.next).foregroundStyle(.primary)
                        }.font(.footnote).monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                    }
                }.font(.subheadline)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RuleDraft: Identifiable {
    let id = UUID()
    var value: RuleChange
}

struct TimelineEditor: View {
    @Binding var timeline: Timeline
    @Environment(\.dismiss) private var dismiss
    @State private var at: String
    @State private var era: String
    @State private var summary: String
    @State private var rules: [RuleDraft]
    @State private var discard = false

    init(timeline: Binding<Timeline>) {
        _timeline = timeline
        _at = State(initialValue: timeline.wrappedValue.at)
        _era = State(initialValue: timeline.wrappedValue.era)
        _summary = State(initialValue: timeline.wrappedValue.summary)
        _rules = State(initialValue: timeline.wrappedValue.rules.map { RuleDraft(value: $0) })
    }

    private var draft: Timeline {
        Timeline(at: at.trimmed, era: era.trimmed, summary: summary.trimmed, rules: rules.map(\.value))
    }

    private func timestamp(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.bold()).foregroundStyle(Color.pine)
            TextField("0318-03-31 18:00", text: text)
                .monospacedDigit().keyboardType(.asciiCapable).autocorrectionDisabled()
            if validTime(value: text.wrappedValue) {
                Text(storyDate(value: text.wrappedValue, era: era.trimmed))
                    .font(.footnote).foregroundStyle(.secondary)
            } else if !text.wrappedValue.isEmpty {
                Text("年4桁、月日と時分は各2桁で入力してください。").font(.caption).foregroundStyle(Color.warningText)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("年号（任意・例　星航暦）", text: $era)
                    if !era.isEmpty {
                        Button("年号を外す") { era = "" }.font(.footnote)
                    }
                    timestamp("作中日時", $at)
                    TextField("現在地・同行者・約束など", text: $summary, axis: .vertical).lineLimit(3...10)
                } footer: {
                    Text("年号は24字まで。年号の変更で日付やルールの適用時刻は変わりません。年は4桁、時刻は24時間制です。\n本編の生成時に日時と状況が更新されます。")
                }
                ForEach($rules) { $item in
                    Section {
                        TextField("対象（例　北門の通行）", text: $item.value.topic)
                        TextField("変更前", text: $item.value.previous, axis: .vertical)
                        TextField("変更後", text: $item.value.next, axis: .vertical)
                        timestamp("決定日時", $item.value.decided)
                        timestamp("適用開始日時", $item.value.starts)
                        Button("この変更を削除", role: .destructive) {
                            let id = item.id
                            rules.removeAll { $0.id == id }
                        }
                    }
                }
                Section {
                    Button("ルールの変更を追加", systemImage: "plus") {
                        rules.append(RuleDraft(value: RuleChange(topic: "", previous: "", next: "", decided: at.trimmed, starts: at.trimmed)))
                    }.disabled(rules.count >= 256)
                } footer: {
                    Text("決定済みの変更を記入します。決定日時は作中日時以前、適用開始は決定以降です。同じ対象に同じ適用開始日時は使えません。")
                }
                if !draft.valid {
                    Text("日時と必須項目を確認してください。状況は4,000字、対象は80字、変更前後は各1,000字までです。")
                        .font(.footnote).foregroundStyle(Color.warningText)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("作中日時とルール").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        if draft == timeline { dismiss() } else { discard = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("反映") { timeline = draft; dismiss() }.disabled(!draft.valid)
                }
            }
            .confirmationDialog("編集を破棄しますか？", isPresented: $discard, titleVisibility: .visible) {
                Button("破棄する", role: .destructive) { dismiss() }
            }
        }.interactiveDismissDisabled(draft != timeline).readingAppearance()
    }
}

extension SceneRecord {
    var changedPages: [WikiPage] {
        after.pages.filter { before.page($0.id) != $0 }
    }
    var newRules: [RuleChange] {
        after.timeline.rules.filter { !before.timeline.rules.contains($0) }
    }
}

struct RecordChanges: View {
    let record: SceneRecord
    let attributes: [PublicAttribute]
    let visit: (String) -> Void

    var body: some View {
        Section("この場面で更新") {
            if record.changedPages.isEmpty && record.newRules.isEmpty && attributes.isEmpty {
                Text("日時と状況のみ").foregroundStyle(.secondary)
            }
            ForEach(attributes, id: \.id) { item in
                if let id = item.pageId, let page = record.after.page(id) {
                    Button { visit(id) } label: {
                        HStack {
                            AttributeRow(item: item, owner: page.title, showChange: true)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                    }.buttonStyle(.plain)
                } else if item.pageId == nil {
                    AttributeRow(item: item, owner: "世界全体", showChange: true)
                }
            }
            ForEach(record.changedPages, id: \.id) { page in
                let old = record.before.page(page.id)
                let headings = page.sections.filter { old?.sections.contains($0) != true }.map(\.heading)
                Button { visit(page.id) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text((old == nil ? "新規　" : "更新　") + page.title).font(.headline)
                            Text(headings.joined(separator: "、")).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
            }
            ForEach(record.newRules, id: \.self) { rule in
                Label(rule.topic + "　" + record.after.timeline.date(rule.starts) + "から " + rule.next, systemImage: "calendar")
            }
        }
    }
}
