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
        var hiddenName: String?
        var speakerLink: URL?
    }

    func blocks(_ text: AttributedString, hideNames: Bool = false) -> [Block] {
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
                var body = line
                var link: URL?
                if hideNames, let quote = chars[line..<end].firstIndex(of: "「") {
                    // Only transfer the hidden name's own link, never one in the speech.
                    let prefix = AttributedString(text[line..<quote])
                    for run in prefix.runs where run.link != nil {
                        if String(prefix[run.range].characters) == label { link = run.link }
                    }
                    body = quote
                }
                result.append(Block(text: AttributedString(text[body..<end]), portrait: parts,
                                    mob: mobs[label], photo: photos[label],
                                    hiddenName: body == line ? nil : label, speakerLink: link))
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
    var preferences = DialoguePreferences()

    var body: some View {
        let content = preferences.style.apply(to: text)
        let size = preferences.size.points
        Group {
            if !preferences.portraits {
                StoryText(content, player: player)
            } else if player {
                HStack(alignment: .top, spacing: 10) {
                    StoryText(content, player: true)
                    if preferences.player, let face = cast.player {
                        Portrait(parts: face, size: size, photo: cast.playerPhoto)
                    }
                }
            } else {
                let blocks = cast.blocks(content, hideNames: !preferences.names)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks.indices, id: \.self) { i in
                        let block = blocks[i]
                        HStack(alignment: .top, spacing: 10) {
                            if let face = block.portrait {
                                // Reserve only the visible face; the 44pt hit target
                                // extends into the spacing without indenting this row.
                                icon(face, block: block, size: size)
                                    .frame(width: size, height: size)
                            }
                            StoryText(block.text).padding(.top, block.portrait == nil ? 0 : max(0, (size - 28) / 2))
                        }
                    }
                }
            }
        }
        .tint(preferences.style == .subtle ? Color.quietLink : Color.pine)
    }

    @ViewBuilder private func icon(_ parts: [UInt32], block: SceneCast.Block, size: CGFloat) -> some View {
        let portrait = Portrait(parts: parts, size: size, photo: block.photo)
        let target = portrait.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        if let mob = block.mob, let editMob {
            Button { editMob(mob) } label: { target }
                .buttonStyle(.plain).accessibilityLabel("\(mob.name)のアイコンを編集")
        } else if let name = block.hiddenName {
            if let url = block.speakerLink {
                Link(destination: url) { target }
                    .buttonStyle(.plain).accessibilityLabel("\(name)の人物ページ")
            } else {
                ZStack { portrait }
                    .accessibilityElement(children: .ignore).accessibilityLabel(name)
            }
        } else {
            portrait
        }
    }
}
