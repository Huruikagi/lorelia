import SwiftUI

struct Dialogue: View {
    let text: AttributedString
    let cast: SceneCast
    var player = false
    var streaming = false
    var editMob: ((MobPortrait) -> Void)? = nil
    var preferences = DialoguePreferences()

    var body: some View {
        let content = preferences.style.apply(to: text)
        Group {
            if !preferences.portraits {
                StoryText(content, player: player)
            } else if player {
                HStack(alignment: .top, spacing: 10) {
                    StoryText(content, player: true)
                    if preferences.player, let speaker = cast.player {
                        icon(speaker)
                    }
                }
            } else {
                let blocks = cast.blocks(content, hideNames: preferences.names != .inline, streaming: streaming)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks.indices, id: \.self) { i in
                        let block = blocks[i]
                        if let speaker = block.speaker {
                            HStack(alignment: .top, spacing: 9) {
                                icon(speaker)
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

    private func icon(_ speaker: SceneSpeaker) -> some View {
        let size = preferences.size.points
        let target = VStack(spacing: 3) {
            Portrait(parts: speaker.parts, size: size, photo: speaker.photo)
            if preferences.names == .below {
                Text(verbatim: speaker.caption)
                    .font(.system(size: size > 40 ? 12 : 11, weight: .medium))
                    .foregroundStyle(Color.quietLink)
                    .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.9)
                    .frame(height: size > 40 ? 16 : 14)
            }
        }
        .frame(width: max(44, size + 4)).frame(minHeight: 44)
        .contentShape(Rectangle())

        return Group {
            if let mob = speaker.mob, let editMob {
                Button { editMob(mob) } label: { target }
                    .buttonStyle(.plain).accessibilityLabel("\(mob.name)のアイコンを編集")
            } else if let link = speaker.link, preferences.terms {
                Link(destination: link) { target }
                    .buttonStyle(.plain).accessibilityLabel("\(speaker.name)の人物ページ")
            } else {
                target.accessibilityElement(children: .ignore).accessibilityLabel(speaker.name)
                    .accessibilityHidden(!player && preferences.names == .inline)
            }
        }
    }
}
