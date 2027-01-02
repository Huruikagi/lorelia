import SwiftUI

struct ItemCorrection: View {
    let history: SharedHistory
    let world: World
    let slots: [String]
    @State var draft: Belonging
    let saved: () -> Void
    @State private var saving = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    private enum Location: String, CaseIterable {
        case bag = "携帯中", worn = "装備中", stored = "保管中"
    }
    @State private var location = Location.bag
    @State private var quantity = ""

    private var corrected: Belonging? {
        guard let count = UInt32(quantity), world.people.contains(where: { $0.id == draft.owner }) else { return nil }
        var item = draft
        item.qty = count
        item.slot = location == .worn && count > 0 ? draft.slot.trimmed : ""
        item.place = location == .stored && count > 0 ? draft.place.trimmed : ""
        if count > 0 {
            if location == .worn && (count != 1 || !(1...24).contains(item.slot.count)) { return nil }
            if location == .stored && !(1...60).contains(item.place.count) { return nil }
        }
        return item
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(draft.name) {
                    Picker("持ち主", selection: $draft.owner) {
                        ForEach(world.people, id: \.id) { person in
                            Text(person.title + (person.id == world.player ? "（あなた）" : "")).tag(person.id)
                        }
                    }
                    HStack {
                        Text("数量")
                        TextField("数量", text: $quantity).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                    Toggle("破損", isOn: $draft.broken)
                }
                Section {
                    if UInt32(quantity) == 0 {
                        Text("使い切った品として残します。")
                    } else {
                        Picker("状態", selection: $location) {
                            ForEach(Location.allCases, id: \.self) { Text($0.rawValue) }
                        }.pickerStyle(.segmented)
                        if location == .worn {
                            HStack {
                                TextField("装備部位（右手、首など）", text: $draft.slot)
                                if !slots.isEmpty {
                                    Menu("部位を選択") {
                                        ForEach(slots, id: \.self) { slot in Button(slot) { draft.slot = slot } }
                                    }
                                }
                            }
                            if UInt32(quantity) != 1 { Text("装備できるのは数量が1の品です。").font(.footnote) }
                        }
                        if location == .stored { TextField("置き場所", text: $draft.place) }
                    }
                } footer: { Text("現在の持ち物を修正し、次の生成に反映します。過去の場面やセーブには影響しません。") }
                if !error.isEmpty { Text(error).foregroundStyle(Color.warningText) }
            }
            .navigationTitle("持ち物を修正").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(corrected == nil || saving)
                }
            }.disabled(saving)
        }
        .interactiveDismissDisabled(saving)
        .onAppear {
            quantity = String(draft.qty)
            location = !draft.slot.isEmpty ? .worn : (draft.place.isEmpty ? .bag : .stored)
        }
        .readingAppearance()
    }

    private func save() {
        guard let item = corrected, let book = history.book, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let state = try await history.local.correct(history.story, item: item)
                book.updateStory(state, preserveEditor: true)
                dismiss()
                saved()
            } catch StoryError.InvalidInventory {
                self.error = "数量や装備部位を確認してください。同じ部位に複数の品は装備できません。"
            } catch {
                self.error = "保存できませんでした。持ち物を開き直してください。"
            }
        }
    }
}
