import SwiftUI

enum DiceDisplay: String, Codable {
    case hidden, result, detail
}

extension Vault {
    var chance: Chance {
        switch chancePreference {
        case "off": .off
        case "rare": .rare
        case "bold": .bold
        default: .standard
        }
    }
}

struct DiceSettings: View {
    @Binding var chance: Chance
    @Binding var display: DiceDisplay

    private var hint: String {
        switch chance {
        case .off: "ダイスと定期抽選を休止します。"
        case .rare: "重要な分岐だけで判定します。"
        case .standard: "不確実な行動や日常の出来事を判定します。"
        case .bold: "予想外の出会いや出来事も積極的に判定します。"
        }
    }

    var body: some View {
        Section {
            Picker("偶然性", selection: $chance) {
                Text("なし").tag(Chance.off)
                Text("控えめ").tag(Chance.rare)
                Text("標準").tag(Chance.standard)
                Text("大胆").tag(Chance.bold)
            }
            Picker("ダイスの表示", selection: $display) {
                Text("非表示").tag(DiceDisplay.hidden)
                Text("判定結果のみ").tag(DiceDisplay.result)
                Text("条件と出目も表示").tag(DiceDisplay.detail)
            }
        } header: { Text("ダイス判定") }
          footer: {
            Text(hint + " 本編のダイス判定は1場面に1回まで。判定や定期抽選の結果を反映するときは追加で生成し、待ち時間と利用枠を使います。非表示でも「この場面の記録」で確認できます。")
          }
    }
}

struct DiceView: View {
    let roll: DiceRoll
    let display: DiceDisplay

    private var outcomes: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(roll.outcomes.indices, id: \.self) { index in
                let item = roll.outcomes[index]
                let low = index == 0 ? 1 : roll.outcomes[index - 1].max + 1
                let selected = low <= roll.value && roll.value <= item.max
                GridRow {
                    Text(low == item.max ? "\(low)" : "\(low)〜\(item.max)").monospacedDigit().fixedSize()
                    Text(item.result)
                    if let sides = roll.outcomes.last?.max, sides > 0 {
                        let weight = Double(item.max) - Double(low) + 1
                        Text(weight / Double(sides), format: .percent.precision(.fractionLength(0...1)))
                            .monospacedDigit().fixedSize()
                    }
                    if selected { Image(systemName: "checkmark").accessibilityLabel("採用") }
                }.foregroundStyle(selected ? Color.pine : Color.secondary)
            }
        }
    }

    var body: some View {
        if display != .hidden {
            VStack(alignment: .leading, spacing: 8) {
                Label { Text(roll.result) } icon: { Image(systemName: "die.face.5").foregroundStyle(Color.pine) }
                    .font(.subheadline.weight(.medium))
                if display == .detail {
                    Text(roll.reason).font(.callout)
                    Text("\(roll.dice)　出目 \(roll.value)").monospacedDigit().foregroundStyle(Color.pine)
                    if let table = roll.table {
                        Text(table.name + (table.created ? "（新規）" : table.change == nil ? "" : "（更新）"))
                            .font(.subheadline.bold())
                        Text(table.usage).foregroundStyle(.secondary)
                        if let change = table.change { Text("更新理由　" + change) }
                        DisclosureGroup("抽選表を見る（未遭遇の候補を含む）") {
                            outcomes.padding(.top, 6)
                        }.id(roll)
                    } else {
                        outcomes
                    }
                }
            }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(Color.pine.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
