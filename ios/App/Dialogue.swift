import SwiftUI

// Resolve only explicit speaker labels against the cast at this turn.
// A later rename or reveal must not change a previous scene.
struct SceneCast {
    var names: [String: [UInt32]] = [:]
    var player: [UInt32]?
    var playerPhoto: String?
    var photos: [String: String] = [:]
    var mobs: [String: MobPortrait] = [:]

    init() {}

    init(_ world: World, mobs roster: [MobPortrait]? = nil) {
        let reserved = Set(world.pages.map(\.title))
        for mob in roster ?? world.mobs where !reserved.contains(mob.name) {
            names[mob.name] = mob.parts
            mobs[mob.name] = mob
        }
        let people = world.people
        let role = people.first { $0.id == world.player }
        player = role?.portraitParts
        playerPhoto = role?.photo
        for (name, matches) in Dictionary(grouping: people, by: \.title) where matches.count == 1 {
            names[name] = matches[0].portraitParts
            photos[name] = matches[0].photo
        }
    }

    func speaker(_ line: String) -> [UInt32]? {
        speakerLabel(line: line).flatMap { names[$0] }
    }

    struct Block {
        let text: AttributedString
        let portrait: [UInt32]?
        var mob: MobPortrait? = nil
        var photo: String? = nil
    }

    func blocks(_ text: AttributedString) -> [Block] {
        var result: [Block] = []
        let chars = text.characters
        var start = chars.startIndex
        var line = start
        while line < chars.endIndex {
            let end = chars[line...].firstIndex(where: { $0.isNewline }) ?? chars.endIndex
            let next = end == chars.endIndex ? end : chars.index(after: end)
            if let label = speakerLabel(line: String(chars[line..<end])), let parts = names[label] {
                if start < line {
                    let prose = text[start..<chars.index(before: line)]
                    if !String(prose.characters).trimmed.isEmpty {
                        result.append(Block(text: AttributedString(prose), portrait: nil))
                    }
                }
                result.append(Block(text: AttributedString(text[line..<end]), portrait: parts, mob: mobs[label], photo: photos[label]))
                start = next
            }
            line = next
        }
        if start < chars.endIndex {
            result.append(Block(text: AttributedString(text[start...]), portrait: nil))
        }
        return result
    }
}

struct Dialogue: View {
    let text: AttributedString
    let cast: SceneCast
    var player = false
    var editMob: ((MobPortrait) -> Void)? = nil
    @AppStorage(DisplayKey.portraits) private var portraits = true

    var body: some View {
        if !portraits {
            StoryText(text, player: player)
        } else if player {
            HStack(alignment: .top, spacing: 10) {
                StoryText(text, player: true)
                if let face = cast.player { Portrait(parts: face, size: 40, photo: cast.playerPhoto) }
            }
        } else {
            let blocks = cast.blocks(text)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(blocks.indices, id: \.self) { i in
                    let block = blocks[i]
                    HStack(alignment: .top, spacing: 10) {
                        if let mob = block.mob, let editMob {
                            Button { editMob(mob) } label: {
                                Portrait(parts: mob.parts, size: 40).contentShape(Circle())
                            }.buttonStyle(.plain).accessibilityLabel("\(mob.name)のアイコンを編集")
                        } else if let face = block.portrait {
                            Portrait(parts: face, size: 40, photo: block.photo)
                        }
                        StoryText(block.text).padding(.top, block.portrait == nil ? 0 : 6)
                    }
                }
            }
        }
    }
}
