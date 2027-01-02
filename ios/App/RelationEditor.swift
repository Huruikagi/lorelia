import SwiftUI

extension WikiSection {
    mutating func addRelation(to person: WikiPage, arrow: String, label: String) {
        // One binding per label. Never retarget a prior link to a namesake.
        let used = Set(wikiLabels(body: body))
        var alias = person.title
        if let existing = links.first(where: { $0.target == person.id && used.contains($0.label) }) {
            alias = existing.label
        } else if used.contains(alias) {
            var n = 2
            repeat {
                let suffix = "（\(n)）"
                alias = String(person.title.unicodeScalars.prefix(80 - suffix.unicodeScalars.count)) + suffix
                n += 1
            } while used.contains(alias)
        }
        if !body.isEmpty && !body.hasSuffix("\n") { body += "\n" }
        body += "\(arrow) [[\(alias)]]：\(label)"
        connect(label: alias, to: person)
    }
}

struct RelationEditor: View {
    let people: [WikiPage]
    let source: WikiPage
    let add: (WikiPage, String, String) -> Void
    @State private var target: WikiPage?
    @State private var choosing = false
    @State private var arrow = "↔"
    @State private var label = ""
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool {
        !label.trimmed.isEmpty && label.unicodeScalars.count <= 120 && !label.contains("[[") &&
        !label.contains("]]") && label.rangeOfCharacter(from: .newlines) == nil
    }

    var body: some View {
        let names = RelationNetwork.displayNames(people)
        let a = names[source.id] ?? (source.title.isEmpty ? "この人" : source.title)
        let b = target.map { names[$0.id] ?? $0.title } ?? "相手"
        NavigationStack {
            Form {
                Section {
                    Button {
                        choosing = true
                    } label: {
                        HStack {
                            Label("相手", systemImage: "person")
                            Spacer()
                            Text(target == nil ? "選ぶ" : b)
                            Image(systemName: "chevron.right")
                        }
                    }
                    Picker("関係の向き", selection: $arrow) {
                        Text("\(a) ↔ \(b)").tag("↔")
                        Text("\(a) → \(b)").tag("→")
                        Text("\(b) → \(a)").tag("←")
                    }.pickerStyle(.inline)
                }
                Section {
                    TextField(arrow == "↔" ? "例　幼なじみ" : "例　師として尊敬している", text: $label)
                } header: { Text("関係の説明") }
                  footer: {
                    Text("120字以内で入力します。「人間関係」に1行追加され、相手の相関図にも表示されます。変更や削除はこの行を編集してください。")
                }
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("関係を追加").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("追加") {
                        if let target { add(target, arrow, label.trimmed); dismiss() }
                    }.disabled(target == nil || !valid)
                }
            }
            .sheet(isPresented: $choosing) {
                RelationPicker(people: people, excluding: source.id) { target = $0 }
            }
        }.readingAppearance()
    }
}
