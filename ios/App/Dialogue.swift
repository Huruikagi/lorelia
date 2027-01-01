import SwiftUI

// Resolve only explicit speaker labels against the cast at this turn.
// A later rename or reveal must not change a previous scene.
struct SceneCast {
    var names: [String: [UInt32]] = [:]
    var player: [UInt32]?
    var playerPhoto: String?
    var playerLink: URL?
    var speakerLinks: [String: URL] = [:]
    var photos: [String: String] = [:]
    var mobs: [String: MobPortrait] = [:]

    init() {}

    init(_ world: World, mobs roster: [MobPortrait]? = nil, turn: UInt32? = nil) {
        let reserved = Set(world.pages.map(\.title))
        for mob in roster ?? world.mobs where !reserved.contains(mob.name) {
            names[mob.name] = mob.parts
            mobs[mob.name] = mob
        }
        let people = world.people
        let role = people.first { $0.id == world.player }
        player = role?.portraitParts
        playerPhoto = role?.photo
        if let turn, let role { playerLink = TranscriptLinks.url(turn: turn, id: role.id) }
        // A portrait identifies its speaker even when the first text link
        // for that person appeared in narration or an earlier line.
        for (name, matches) in Dictionary(grouping: people, by: \.title) where matches.count == 1 {
            names[name] = matches[0].portraitParts
            photos[name] = matches[0].photo
            if let turn { speakerLinks[name] = TranscriptLinks.url(turn: turn, id: matches[0].id) }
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
        var speakerName: String?
        var speakerLink: URL?
    }

    func blocks(_ text: AttributedString, hideNames: Bool = false, streaming: Bool = false) -> [Block] {
        var result: [Block] = []
        let chars = text.characters
        var start = chars.startIndex
        var line = start
        while line < chars.endIndex {
            let end = chars[line...].firstIndex(where: { $0.isNewline }) ?? chars.endIndex
            let next = end == chars.endIndex ? end : chars.index(after: end)
            // Only the live tail may lack its closing quote. Keep the original
            // text intact and use the same strict speaker parser as saved lines.
            var candidate = String(chars[line..<end])
            if streaming, end == chars.endIndex, candidate.contains("「"), !candidate.contains("」") {
                candidate.append("」")
            }
            if let label = speakerLabel(line: candidate), let parts = names[label] {
                if start < line {
                    let prose = text[start..<chars.index(before: line)]
                    if !String(prose.characters).trimmed.isEmpty {
                        result.append(Block(text: AttributedString(prose), portrait: nil))
                    }
                }
                var body = line
                if hideNames, let quote = chars[line..<end].firstIndex(of: "「") {
                    body = quote
                }
                result.append(Block(text: AttributedString(text[body..<end]), portrait: parts,
                                    mob: mobs[label], photo: photos[label],
                                    speakerName: label, speakerLink: speakerLinks[label]))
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
    var streaming = false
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
                        icon(face, size: size, photo: cast.playerPhoto, name: "主人公", link: cast.playerLink)
                    }
                }
            } else {
                let blocks = cast.blocks(content, hideNames: !preferences.names, streaming: streaming)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks.indices, id: \.self) { i in
                        let block = blocks[i]
                        HStack(alignment: .top, spacing: 10) {
                            if let face = block.portrait {
                                icon(face, size: size, photo: block.photo, name: block.speakerName,
                                     link: block.speakerLink, mob: block.mob)
                            }
                            StoryText(block.text).padding(.top, block.portrait == nil ? 0 : max(0, (size - 28) / 2))
                        }
                    }
                }
            }
        }
        .tint(preferences.style == .subtle ? Color.quietLink : Color.pine)
    }

    private func icon(_ parts: [UInt32], size: CGFloat, photo: String?, name: String?,
                      link: URL?, mob: MobPortrait? = nil) -> some View {
        let portrait = Portrait(parts: parts, size: size, photo: photo)
        let target = portrait.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        return Group {
            if let mob, let editMob {
                Button { editMob(mob) } label: { target }
                    .buttonStyle(.plain).accessibilityLabel("\(mob.name)のアイコンを編集")
            } else if let name, let link, preferences.terms {
                Link(destination: link) { target }
                    .buttonStyle(.plain).accessibilityLabel("\(name)の人物ページ")
            } else if let name, !preferences.names && !player {
                ZStack { portrait }
                    .accessibilityElement(children: .ignore).accessibilityLabel(name)
            } else {
                portrait
            }
        }
        // Keep the 44pt hit target without indenting a tappable row.
        .frame(width: size, height: size)
    }
}
