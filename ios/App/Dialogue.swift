import SwiftUI

// Resolve only explicit speaker labels against the cast at this turn.
// A later rename or reveal must not change a previous scene.
struct SceneCast {
    var names: [String: [UInt32]] = [:]
    var player: [UInt32]?

    init() {}

    init(_ world: World) {
        let people = world.people
        player = people.first { $0.id == world.player }?.portraitParts
        for (name, matches) in Dictionary(grouping: people, by: \.title) where matches.count == 1 {
            names[name] = matches[0].portraitParts
        }
    }

    func speaker(_ line: String) -> [UInt32]? {
        let text = line.trimmed
        guard text.hasSuffix("」"), let quote = text.firstIndex(of: "「"),
              quote != text.startIndex, text.filter({ $0 == "「" }).count == 1,
              text.filter({ $0 == "」" }).count == 1 else { return nil }
        let label = String(text[..<quote]).trimmed
        if let face = names[label] { return face }
        guard label.hasSuffix("：") || label.hasSuffix(":") else { return nil }
        return names[String(label.dropLast()).trimmed]
    }

    struct Block {
        let text: AttributedString
        let portrait: [UInt32]?
    }

    func blocks(_ text: AttributedString) -> [Block] {
        var result: [Block] = []
        let chars = text.characters
        var start = chars.startIndex
        var line = start
        while line < chars.endIndex {
            let end = chars[line...].firstIndex(where: { $0.isNewline }) ?? chars.endIndex
            let next = end == chars.endIndex ? end : chars.index(after: end)
            if let parts = speaker(String(chars[line..<end])) {
                if start < line {
                    let prose = text[start..<chars.index(before: line)]
                    if !String(prose.characters).trimmed.isEmpty {
                        result.append(Block(text: AttributedString(prose), portrait: nil))
                    }
                }
                result.append(Block(text: AttributedString(text[line..<end]), portrait: parts))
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
    @AppStorage(DisplayKey.portraits) private var portraits = true

    var body: some View {
        if !portraits {
            StoryText(text, player: player)
        } else if player {
            HStack(alignment: .top, spacing: 10) {
                StoryText(text, player: true)
                if let face = cast.player { Portrait(parts: face, size: 40) }
            }
        } else {
            let blocks = cast.blocks(text)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(blocks.indices, id: \.self) { i in
                    let block = blocks[i]
                    HStack(alignment: .top, spacing: 10) {
                        if let face = block.portrait { Portrait(parts: face, size: 40) }
                        StoryText(block.text).padding(.top, block.portrait == nil ? 0 : 6)
                    }
                }
            }
        }
    }
}
