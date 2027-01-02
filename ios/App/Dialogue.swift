import SwiftUI

// Resolve only explicit speaker labels against the cast at this turn.
// A later rename or reveal must not change a previous scene.
struct SceneCast {
    var names: [String: [UInt32]] = [:]
    var shortNames: [String: String] = [:]
    var playerName = "主人公"
    var playerShortName: String?
    var player: [UInt32]?
    var playerPhoto: String?
    var playerLink: URL?
    var speakerLinks: [String: URL] = [:]
    var photos: [String: String] = [:]
    var mobs: [String: MobPortrait] = [:]

    init() {}

    init(_ world: World, roster: World? = nil, turn: UInt32? = nil) {
        let reserved = Set(world.pages.map(\.title))
        for mob in roster?.mobs ?? world.mobs where !reserved.contains(mob.name) {
            names[mob.name] = mob.parts
            mobs[mob.name] = mob
        }
        let people = world.people
        // Apply edits up to the next turn, without exposing later identities.
        let edits = Dictionary(uniqueKeysWithValues: (roster?.people ?? []).map { ($0.id, $0) })
        func shortName(_ page: WikiPage) -> String? {
            let edited = edits[page.id].flatMap { $0.title == page.title ? $0 : nil }
            let name = (edited ?? page).shortName
            return name.isEmpty ? nil : name
        }
        let role = people.first { $0.id == world.player }
        if let role {
            playerName = role.title
            playerShortName = shortName(role)
        }
        player = role?.portraitParts
        playerPhoto = role?.photo
        if let turn, let role { playerLink = TranscriptLinks.url(turn: turn, id: role.id) }
        // A portrait identifies its speaker even when the first text link
        // for that person appeared in narration or an earlier line.
        for (name, matches) in Dictionary(grouping: people, by: \.title) where matches.count == 1 {
            names[name] = matches[0].portraitParts
            shortNames[name] = shortName(matches[0])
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
                        icon(face, size: size, photo: cast.playerPhoto, name: cast.playerName,
                             caption: cast.playerShortName, link: cast.playerLink)
                    }
                }
            } else {
                let blocks = cast.blocks(content, hideNames: preferences.names != .inline, streaming: streaming)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks.indices, id: \.self) { i in
                        let block = blocks[i]
                        if let face = block.portrait, let name = block.speakerName {
                            HStack(alignment: .top, spacing: 9) {
                                icon(face, size: size, photo: block.photo, name: name, caption: cast.shortNames[name],
                                     link: block.speakerLink, mob: block.mob)
                                StoryText(block.text, style: .speech)
                            }
                        } else {
                            StoryText(block.text)
                                .padding(.top, i > 0 ? 6 : 0)
                                .padding(.bottom, i + 1 < blocks.count ? 6 : 0)
                        }
                    }
                }
            }
        }
        .tint(preferences.style == .subtle ? Color.quietLink : Color.pine)
    }

    private func icon(_ parts: [UInt32], size: CGFloat, photo: String?, name: String,
                      caption: String?, link: URL?, mob: MobPortrait? = nil) -> some View {
        let below = preferences.names == .below
        let target = VStack(spacing: 3) {
            Portrait(parts: parts, size: size, photo: photo)
            if below {
                Text(verbatim: caption ?? name)
                    .font(.system(size: size > 40 ? 12 : 11, weight: .medium))
                    .foregroundStyle(Color.quietLink)
                    .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.9)
                    .frame(height: size > 40 ? 16 : 14)
            }
        }
        .frame(width: max(44, size + 4)).frame(minHeight: 44)
        .contentShape(Rectangle())

        return Group {
            if let mob, let editMob {
                Button { editMob(mob) } label: { target }
                    .buttonStyle(.plain).accessibilityLabel("\(mob.name)のアイコンを編集")
            } else if let link, preferences.terms {
                Link(destination: link) { target }
                    .buttonStyle(.plain).accessibilityLabel("\(name)の人物ページ")
            } else {
                target.accessibilityElement(children: .ignore).accessibilityLabel(name)
                    .accessibilityHidden(!player && preferences.names == .inline)
            }
        }
    }
}
