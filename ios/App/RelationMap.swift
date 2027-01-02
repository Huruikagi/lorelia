import SwiftUI

enum WikiRoute: Hashable {
    case article(String)
    case map(String)
}

extension View {
    func wikiDestinations<Article: View>(world: World, memories: SharedHistory?, path: Binding<[WikiRoute]>,
                                         @ViewBuilder article: @escaping (WikiPage) -> Article) -> some View {
        navigationDestination(for: WikiRoute.self) { route in
            switch route {
            case .article(let id):
                if let page = world.page(id) { article(page) }
            case .map(let id):
                if let person = world.page(id), person.category == "人物" {
                    RelationMap(world: world, center: person, memories: memories) {
                        path.wrappedValue.append(.map($0.id))
                    }
                    .id([id, world.player, memories?.story.revision ?? "", String(memories?.through ?? 0)])
                } else {
                    ContentUnavailableView("人物ページがありません", systemImage: "person.slash")
                }
            }
        }
    }
}

// Resolve labels once per world snapshot. Captions and names never serve as graph keys.
struct RelationNetwork {
    let people: [WikiPage]
    let names: [String: String]
    let edges: [PersonRelation]
    let player: String

    struct Neighbor: Identifiable {
        let page: WikiPage
        let edges: [PersonRelation]
        let bond: PublicBond?
        var id: String { page.id }
    }

    init(world: World) {
        people = world.people
        player = world.player
        edges = personRelations(world: world)
        names = Self.displayNames(people)
    }

    static func displayNames(_ people: [WikiPage]) -> [String: String] {
        var result = [String: String]()
        for (title, group) in Dictionary(grouping: people, by: \.title) {
            for (index, person) in group.enumerated() {
                result[person.id] = group.count == 1 ? title : "\(title)（\(index + 1)）"
            }
        }
        return result
    }

    func neighbors(of center: String, bonds: [PublicBond]) -> [Neighbor] {
        var links = [String: [PersonRelation]]()
        for edge in edges where edge.source == center || edge.target == center {
            links[edge.source == center ? edge.target : edge.source, default: []].append(edge)
        }
        var history = [String: PublicBond]()
        for bond in bonds where player == center || bond.person == center {
            history[player == center ? bond.person : player] = bond
        }
        return people.compactMap { person in
            guard person.id != center, links[person.id] != nil || history[person.id] != nil else { return nil }
            return Neighbor(page: person, edges: links[person.id] ?? [], bond: history[person.id])
        }
    }
}

struct RelationPicker: View {
    let people: [WikiPage]
    var excluding: String? = nil
    let choose: (WikiPage) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let names = RelationNetwork.displayNames(people)
        NavigationStack {
            List(people.filter { $0.id != excluding && (query.trimmed.isEmpty || ($0.title + $0.shortName + $0.excerpt).localizedStandardContains(query.trimmed)) }, id: \.id) { page in
                Button {
                    dismiss()
                    choose(page)
                } label: {
                    HStack(spacing: 12) {
                        Portrait(parts: page.portraitParts, size: 46, photo: page.photo)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(names[page.id] ?? page.title).font(.headline)
                            Text(page.excerpt).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }.buttonStyle(.plain)
            }
            .searchable(text: $query, prompt: "名前・短縮名・紹介文を検索")
            .navigationTitle("人物を選ぶ").navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden).background(Color.paper)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
            }
        }.readingAppearance()
    }
}

struct RelationMap: View {
    let world: World
    let center: WikiPage
    let memories: SharedHistory?
    let select: (WikiPage) -> Void
    @State private var choosing = false
    @State private var bonds = [PublicBond]()
    @State private var loading = true
    @State private var failed = false
    @State private var walk: Walk?

    private struct Walk: Identifiable {
        let person: WikiPage
        var id: String { person.id }
    }

    var body: some View {
        let graph = RelationNetwork(world: world)
        let neighbors = graph.neighbors(of: center.id, bonds: bonds)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("つながり \(neighbors.count)人").font(.subheadline.bold()).foregroundStyle(.secondary)
                    Spacer()
                    Button("人物を選ぶ", systemImage: "person.2", action: { choosing = true })
                        .font(.subheadline.bold()).buttonStyle(.bordered)
                }.padding(.bottom, 12)
                NavigationLink(value: WikiRoute.article(center.id)) {
                    HStack(spacing: 14) {
                        Portrait(parts: center.portraitParts, size: 64, photo: center.photo)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(center.id == world.player ? "あなたの役" : "中心の人物").font(.caption.bold()).foregroundStyle(Color.pine)
                            Text(graph.names[center.id] ?? center.title).font(.title2.bold())
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "book").foregroundStyle(Color.pine)
                    }
                    .padding(14).background(Color.pine.opacity(0.11), in: RoundedRectangle(cornerRadius: 20))
                }.buttonStyle(.plain).accessibilityHint("人物ページを開く")
                ForEach(neighbors) { neighbor in
                    branch(neighbor, graph: graph, last: neighbor.id == neighbors.last?.id)
                }
                if failed {
                    Text("あなたとの歩みを読み込めませんでした。").foregroundStyle(Color.warningText).padding(.top)
                } else if loading {
                    ProgressView().padding()
                } else if neighbors.isEmpty {
                    Label("まだ関係が記録されていません", systemImage: "person.2")
                        .font(.headline).padding(.top, 26)
                    Text("人物ページの「人間関係」に関係を追加するか、物語であなたとの歩みが記録されると、ここにつながりが現れます。")
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
                } else {
                    Text("顔か名前をタップすると、その人を中心にたどれます。本のマークで人物ページを開きます。")
                        .font(.footnote).foregroundStyle(.secondary).padding(.top, 18)
                }
            }.padding(16)
        }
        .background(Color.paper)
        .navigationTitle("人物相関図").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $choosing) {
            RelationPicker(people: graph.people) { if $0.id != center.id { select($0) } }
        }
        .sheet(item: $walk) { item in
            if let memories {
                BondHistory(history: memories, player: world.player, person: item.person, clock: world.timeline)
            }
        }
        .task {
            defer { loading = false }
            guard let memories else { return }
            do {
                let results = try await memories.local.bonds(memories.story, player: world.player, through: memories.through)
                try Task.checkCancellation()
                bonds = results
            } catch { failed = !Task.isCancelled }
        }
    }

    private func branch(_ neighbor: RelationNetwork.Neighbor, graph: RelationNetwork, last: Bool) -> some View {
        let page = neighbor.page
        let name = graph.names[page.id] ?? page.title
        return HStack(spacing: 0) {
            // A single vertical spine stays aligned as text wraps or grows.
            Path { path in
                path.move(to: CGPoint(x: 18, y: 0))
                path.addLine(to: CGPoint(x: 18, y: 40))
                path.addQuadCurve(to: CGPoint(x: 30, y: 52), control: CGPoint(x: 18, y: 52))
                path.addLine(to: CGPoint(x: 38, y: 52))
            }.stroke(Color.pine.opacity(0.55), lineWidth: 2)
            .frame(width: 38, height: 54)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(alignment: .leading) {
                if !last { Rectangle().fill(Color.pine.opacity(0.55)).frame(width: 2).padding(.leading, 17).padding(.top, 40) }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    NavigationLink(value: WikiRoute.map(page.id)) {
                        HStack(spacing: 10) {
                            Portrait(parts: page.portraitParts, size: 48, photo: page.photo)
                            VStack(alignment: .leading, spacing: 3) {
                                if page.id == world.player { Text("あなた").font(.caption.bold()).foregroundStyle(Color.pine) }
                                Text(name).font(.headline)
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityHint("この人を中心にする")
                    NavigationLink(value: WikiRoute.article(page.id)) {
                        Image(systemName: "book").frame(width: 44, height: 44)
                    }.accessibilityLabel("\(name)の人物ページ")
                }
                ForEach(neighbor.edges.indices, id: \.self) { i in
                    let edge = neighbor.edges[i]
                    let from = graph.names[edge.source] ?? ""
                    let to = graph.names[edge.target] ?? ""
                    VStack(alignment: .leading, spacing: 3) {
                        Text(edge.mutual ? "\(graph.names[center.id] ?? center.title) ↔ \(name)" : "\(from) → \(to)")
                            .font(.caption.bold()).foregroundStyle(Color.pine)
                        Text(edge.label).font(.subheadline)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(edge.mutual ? "\(from)と\(to)、\(edge.label)" : "\(from)から\(to)へ、\(edge.label)")
                }
                if let bond = neighbor.bond {
                    Button {
                        if let person = world.page(bond.person) { walk = Walk(person: person) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(bond.relation).font(.subheadline.bold())
                                Text("あなたとの歩み · \(turnLabel(bond.turn))").font(.caption)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption)
                        }.padding(10).background(Color.pine.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }.multilineTextAlignment(.leading)
                }
            }
            .padding(12).background(Color.surface, in: RoundedRectangle(cornerRadius: 18))
            .padding(.top, 16)
        }
    }
}

private struct BondHistory: View {
    let history: SharedHistory
    let player: String
    let person: WikiPage
    let clock: Timeline
    @State private var moments: [SharedMoment]?
    @State private var failed = false

    var body: some View {
        Group {
            if let moments {
                SharedHistoryList(history: history, person: person, clock: clock, moments: moments)
            } else if failed {
                Text("二人の歩みを読み込めませんでした。")
            } else { ProgressView() }
        }.task {
            do {
                moments = try await history.load(player: player, person: person.id)
            } catch { failed = !Task.isCancelled }
        }
    }
}
