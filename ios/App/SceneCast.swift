import Foundation

// Each row carries the exact identity resolved at that turn. Only the full
// name participates in matching, even when several people share a caption.
struct SceneSpeaker: Equatable {
    let name: String
    let parts: [UInt32]
    var shortName: String?
    var photo: String?
    var link: URL?
    var mob: MobPortrait?

    var caption: String { shortName ?? name }
}

struct SceneCast: Equatable {
    let player: SceneSpeaker?
    private let speakers: [String: SceneSpeaker]

    init(speakers: [SceneSpeaker] = [], player: SceneSpeaker? = nil) {
        self.player = player
        self.speakers = Dictionary(grouping: speakers, by: \.name)
            .compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    init(_ world: World, roster: World? = nil, turn: UInt32? = nil) {
        // The next turn's input freezes edits. Never borrow a later identity.
        let edits = Dictionary(uniqueKeysWithValues: (roster?.people ?? []).map { ($0.id, $0) })
        var role: SceneSpeaker?
        var cast = world.people.map { page in
            let edited = edits[page.id].flatMap { $0.title == page.title ? $0 : nil }
            let shortName = (edited ?? page).shortName
            let speaker = SceneSpeaker(name: page.title, parts: page.portraitParts,
                                       shortName: shortName.isEmpty ? nil : shortName, photo: page.photo,
                                       link: turn.flatMap { TranscriptLinks.url(turn: $0, id: page.id) })
            if page.id == world.player { role = speaker }
            return speaker
        }
        let reserved = Set(world.pages.map(\.title))
        for mob in roster?.mobs ?? world.mobs where !reserved.contains(mob.name) {
            cast.append(SceneSpeaker(name: mob.name, parts: mob.parts, mob: mob))
        }
        self.init(speakers: cast, player: role)
    }

    subscript(_ name: String) -> SceneSpeaker? { speakers[name] }

    func speaker(_ line: String, streaming: Bool = false) -> SceneSpeaker? {
        // Only the live tail may lack its closing quote. Keep the source intact.
        let open = streaming && line.contains("「") && !line.contains("」")
        return speakerLabel(line: open ? line + "」" : line).flatMap { speakers[$0] }
    }

    struct Block {
        let text: AttributedString
        let speaker: SceneSpeaker?
    }

    func blocks(_ text: AttributedString, hideNames: Bool = false, streaming: Bool = false) -> [Block] {
        var result: [Block] = []
        let chars = text.characters
        var start = chars.startIndex
        var line = start
        while line < chars.endIndex {
            let end = chars[line...].firstIndex(where: { $0.isNewline }) ?? chars.endIndex
            let next = end == chars.endIndex ? end : chars.index(after: end)
            if let speaker = speaker(String(chars[line..<end]), streaming: streaming && end == chars.endIndex) {
                if start < line {
                    let prose = text[start..<chars.index(before: line)]
                    if !String(prose.characters).trimmed.isEmpty {
                        result.append(Block(text: AttributedString(prose), speaker: nil))
                    }
                }
                var body = line
                if hideNames, let quote = chars[line..<end].firstIndex(of: "「") {
                    body = quote
                }
                result.append(Block(text: AttributedString(text[body..<end]), speaker: speaker))
                start = next
            }
            line = next
        }
        if start < chars.endIndex {
            result.append(Block(text: AttributedString(text[start...]), speaker: nil))
        }
        return result
    }
}
