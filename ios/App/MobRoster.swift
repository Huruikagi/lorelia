import SwiftUI

extension MobPortrait: Identifiable {
    public var id: String { name }
}

extension World {
    mutating func setMob(_ mob: MobPortrait) {
        if let index = mobs.firstIndex(where: { $0.name == mob.name }) {
            mobs[index] = mob
        } else {
            mobs.append(mob)
        }
    }
}

struct MobRoster: View {
    @ObservedObject var book: Book
    @State private var name = ""
    @State private var edit: MobPortrait?
    @State private var remove: MobPortrait?
    @State private var filter = ""

    private var conflict: Bool {
        book.editor.pages.contains { $0.title == name.trimmed } ||
            book.editor.mobs.contains { $0.name == name.trimmed }
    }

    private var matches: [MobPortrait] {
        book.editor.mobs.reversed().filter {
            filter.isEmpty || $0.name.localizedStandardContains(filter)
        }
    }

    var body: some View {
        List {
            Section {
                TextField("例　ゴブリンA", text: $name)
                Button("絵柄を選ぶ", systemImage: "person.crop.circle.badge.plus") {
                    edit = MobPortrait(name: name.trimmed, parts: mobStyles()[0].parts)
                }.disabled(conflict || !validMobName(name: name.trimmed) || book.editor.mobs.count >= 256)
            } header: { Text("脇役を追加") } footer: {
                if book.editor.mobs.count >= 256 {
                    Text("登録できる脇役は256人までです。")
                } else if !name.trimmed.isEmpty && conflict {
                    Text("この名前は登録済みです。")
                } else {
                    Text("台詞の「」の前に付く名前を入力します。人物ページを作らずに、同じ世界でこの名前の台詞に顔を付けられます。")
                }
            }
            Section {
                ForEach(matches) { mob in
                    Button { edit = mob } label: {
                        HStack(spacing: 14) {
                            Portrait(parts: mob.parts, size: 48)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mob.name).font(.headline)
                                if book.editor.people.contains(where: { $0.title == mob.name }) {
                                    Text("同名の人物ページを優先中").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "pencil").foregroundStyle(Color.pine)
                        }
                    }.buttonStyle(.plain)
                    .swipeActions {
                        Button("解除", role: .destructive) { remove = mob }
                    }
                }
                if matches.isEmpty {
                    Text(filter.isEmpty ? "まだ脇役は登録されていません。" : "一致する名前がありません。")
                        .foregroundStyle(.secondary)
                }
            } header: { Text("この世界の脇役") }
        }
        .searchable(text: $filter, prompt: "名前を検索")
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("モブアイコン").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $edit) { mob in
            AvatarEditor(parts: mob.parts, mobName: mob.name) { parts in
                book.editor.setMob(MobPortrait(name: mob.name, parts: parts))
                if name.trimmed == mob.name { name = ""; filter = "" }
            }
        }
        .confirmationDialog("モブアイコンを解除しますか？", isPresented: Binding(
            get: { remove != nil }, set: { if !$0 { remove = nil } }
        ), titleVisibility: .visible, presenting: remove) { mob in
            Button("「\(mob.name)」を解除", role: .destructive) {
                book.editor.mobs.removeAll { $0.name == mob.name }
            }
        }
    }
}
