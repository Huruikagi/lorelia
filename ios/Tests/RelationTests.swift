import XCTest
@testable import Lorelia

final class RelationTests: XCTestCase {
    func testMapUsesIdsEvenWhenLinkLabelsAndNamesCollide() throws {
        var world = try StoryFixtures.sample()
        let me = world.pages[0]
        var first = me
        first.id = "a"
        var second = me
        second.id = "b"
        world.replacePage(first)
        world.replacePage(second)
        var edited = me
        var section = WikiSection(heading: "人間関係", body: "昔の[[ミナ]]", links: [WikiLink(label: "ミナ", target: "deleted")])
        section.addRelation(to: first, arrow: "→", label: "師と仰ぐ")
        section.addRelation(to: second, arrow: "←", label: "村を案内した")
        section.addRelation(to: second, arrow: "↔", label: "同僚")
        edited.sections.append(section)
        world.replacePage(edited)
        XCTAssertEqual(section.links.map(\.target), ["deleted", "a", "b"])
        let graph = RelationNetwork(world: world)
        XCTAssertEqual(Set(graph.names.values).count, 3)
        let contacts = graph.neighbors(of: me.id, bonds: [PublicBond(person: "a", relation: "師弟", turn: 1),
                                                         PublicBond(person: "deleted", relation: "旧友", turn: 0)])
        XCTAssertEqual(contacts.map(\.id), ["a", "b"])
        XCTAssertEqual(contacts[0].bond?.relation, "師弟")
        XCTAssertEqual(contacts[1].edges.count, 2)
        XCTAssertEqual(contacts[1].edges.first?.source, "b")
        let reverse = graph.neighbors(of: "a", bonds: [])
        XCTAssertEqual(reverse.map(\.id), [me.id])
        XCTAssertEqual(reverse.first?.edges.first?.target, "a")
    }

    func testArchivedCenterOnlyKnowsMilestonesReachedByThen() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "relations", root: root)
        let state = try await StoryFixtures.friendship(local)
        let world = try XCTUnwrap(state.world)
        let before = try XCTUnwrap(SharedHistory(local: local, story: state, turn: 2, before: true))
        let earlier = try await local.bonds(state, player: world.player, through: before.through)
        let current = try await local.bonds(state, player: world.player, through: state.turnCount)
        let graph = RelationNetwork(world: world)
        let friend = try XCTUnwrap(world.people.last)
        XCTAssertEqual(graph.neighbors(of: friend.id, bonds: earlier).first?.bond?.relation, "恩人")
        XCTAssertEqual(graph.neighbors(of: world.player, bonds: current).first?.bond?.relation, "友人")
        XCTAssertNil(SharedHistory(local: local, story: state, turn: 0, before: true))
    }
}
