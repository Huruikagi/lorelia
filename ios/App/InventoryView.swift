import SwiftUI

extension Belonging {
    var location: String {
        if qty == 0 { return "手元になし" }
        if !place.isEmpty { return place + "に保管" }
        return slot.isEmpty ? "携帯中" : slot + "に装備中"
    }

    var symbol: String {
        if qty == 0 { return "clock.arrow.circlepath" }
        if broken { return "wrench.and.screwdriver" }
        if !place.isEmpty { return "archivebox" }
        return slot.isEmpty ? "bag" : "figure.stand"
    }
}

enum BagTab: String, CaseIterable {
    case own = "所持品", worn = "装備", others = "ほかの人", past = "使用済み"
}

struct InventoryView: View {
    let history: SharedHistory
    let world: World
    var editable = false
    @State var tab: BagTab = .own
    @State private var pack: Inventory?
    @State private var wallets: [PublicAttribute] = []
    @State private var failed = false

    var body: some View {
        List {
            if failed {
                Text("持ち物を読み込めませんでした。").foregroundStyle(Color.warningText)
            } else if let pack {
                if !wallets.isEmpty {
                    Section {
                        ForEach(wallets, id: \.id) { row in
                            NavigationLink {
                                WalletHistory(wallet: row, history: history, clock: world.timeline)
                            } label: {
                                HStack {
                                    Image(systemName: "wallet.bifold").foregroundStyle(Color.pine)
                                    AttributeRow(item: row)
                                }
                            }.accessibilityHint("入出金履歴を開きます")
                        }
                    }
                }
                Picker("持ち物の表示", selection: $tab) {
                    ForEach(BagTab.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                contents(pack)
            } else { ProgressView() }
        }
        .navigationTitle(editable ? "持ち物と装備" : turnLabel(history.through) + "の持ち物")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(Color.paper)
        .task(id: history.attributeKey) {
            do {
                let items = try await history.local.inventory(history.story, through: editable ? nil : history.through)
                let attributes = try await history.local.attributes(history.story, through: history.through)
                try Task.checkCancellation()
                wallets = attributes.filter { $0.pageId == world.player && $0.isWallet }
                pack = items
                failed = false
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    @ViewBuilder private func contents(_ pack: Inventory) -> some View {
        let owned = pack.items.filter { $0.owner == world.player && $0.qty > 0 }
        switch tab {
        case .own:
            if owned.isEmpty {
                hint("まだ持ち物はありません", "買い物や贈り物など、物語の中で手に入れた品がここに残ります。")
            }
            group("身につけている品", owned.filter { !$0.slot.isEmpty }, pack)
            group("携帯中", owned.filter { $0.slot.isEmpty && $0.place.isEmpty }, pack)
            group("置いてある品", owned.filter { !$0.place.isEmpty }, pack)
        case .worn:
            if pack.slots.isEmpty {
                hint("装備部位は未設定です", "物語や装いに合わせて、身につける場所が増えていきます。")
            } else {
                Section("装備部位") {
                    ForEach(pack.slots, id: \.self) { slot in
                        if let item = owned.first(where: { $0.slot == slot }) {
                            link(item, slots: pack.slots) {
                                LabeledContent(slot, value: item.name + (item.broken ? "（破損）" : ""))
                            }
                        } else {
                            LabeledContent(slot, value: "空き").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        case .others:
            let others = pack.items.filter { $0.owner != world.player && $0.qty > 0 }
            if others.isEmpty {
                hint("まだ記録はありません", "人に贈った品や、誰かが身につけているのを見た品を確認できます。")
            } else {
                Text("最後に知ったときの持ち物です。品物を選ぶと、受け渡した場面を読み返せます。")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
                ForEach(Array(Set(others.map(\.owner))).sorted(by: {
                    (world.page($0)?.title ?? "") < (world.page($1)?.title ?? "")
                }), id: \.self) { id in
                    group(world.page(id)?.title ?? "以前の持ち主", others.filter { $0.owner == id }, pack)
                }
            }
        case .past:
            let past = pack.items.filter { $0.qty == 0 }
            if past.isEmpty {
                hint("使い切った品はありません", "贈った品は「ほかの人」から確認できます。")
            } else { group("使い切った品", past, pack) }
        }
    }

    private func hint(_ title: String, _ text: String) -> some View {
        ContentUnavailableView(title, systemImage: "bag", description: Text(text)).listRowBackground(Color.clear)
    }

    @ViewBuilder private func group(_ title: String, _ items: [Belonging], _ pack: Inventory) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items, id: \.id) { item in
                    link(item, slots: pack.slots) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: item.symbol).frame(width: 24).foregroundStyle(Color.pine)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.name).font(.headline)
                                Text(item.origin).font(.subheadline).foregroundStyle(.secondary)
                                Text((item.broken ? "破損　" : "") + item.location)
                                    .font(.caption.bold()).foregroundStyle(item.broken ? Color.warningText : Color.pine)
                            }
                            Spacer(minLength: 4)
                            if item.qty > 0 { Text("× \(item.qty)").monospacedDigit().fixedSize() }
                        }.padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private func link<Label: View>(_ item: Belonging, slots: [String], @ViewBuilder label: () -> Label) -> some View {
        NavigationLink {
            ItemDetail(history: history, world: world, item: item, slots: slots, editable: editable)
        } label: { label() }
    }
}

struct ItemDetail: View {
    let history: SharedHistory
    let world: World
    let item: Belonging
    let slots: [String]
    var editable = false
    @State private var moments: [ItemMemory]?
    @State private var failed = false
    @State private var article: SceneArticle?
    @State private var editing = false
    @Environment(\.dismiss) private var dismiss

    private var toolPage: WikiPage? {
        if let id = item.tool { return world.page(id) }
        // A tool page may have been written after the item was acquired.
        let matches = world.pages.filter { $0.category == "道具" && $0.title == item.name }
        return matches.count == 1 ? matches.first : nil
    }

    var body: some View {
        List {
            Section {
                Label(item.name, systemImage: item.symbol).font(.title3.bold()).foregroundStyle(Color.pine)
                LabeledContent("持ち主", value: world.page(item.owner)?.title ?? "不明")
                LabeledContent("数量", value: item.qty.formatted())
                LabeledContent("状態", value: (item.broken ? "破損・" : "") + item.location)
                if let page = toolPage {
                    Button { article = SceneArticle(world: world, page: page, turn: history.through) } label: {
                        Label("設定集で「\(page.title)」を読む", systemImage: "book")
                    }
                }
            }
            Section {
                if failed { Text("来歴を読み込めませんでした。").foregroundStyle(Color.warningText) }
                else if let moments {
                    ForEach(moments, id: \.turn) { moment in
                        NavigationLink {
                            SharedScene(history: history, turn: moment.turn)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(turnLabel(moment.turn)).font(.caption.bold()).foregroundStyle(Color.pine)
                                Text(moment.note).lineSpacing(4)
                            }.padding(.vertical, 4)
                        }
                    }
                } else { ProgressView() }
            } header: { Text("この品の思い出") }
              footer: { Text("選んだ場面の会話と地の文を読み返せます。") }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("品物の来歴").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if editable { Button("修正") { editing = true } }
        }
        .sheet(item: $article) { ArticleSheet(item: $0, memories: history) }
        .sheet(isPresented: $editing) {
            ItemCorrection(history: history, world: world, slots: slots, draft: item) { dismiss() }
        }
        .task(id: history.attributeKey + item.id) {
            do {
                let rows = try await history.local.itemMemories(history.story, id: item.id, through: history.through)
                try Task.checkCancellation()
                moments = rows
                failed = false
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
