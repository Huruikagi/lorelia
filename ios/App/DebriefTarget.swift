#if LORELIA_DEBRIEF
import Foundation

enum DebriefTarget: String, CaseIterable, Codable {
    case scene, world, revision, page, broaden, deepen, suggestions, interlude

    init?(kind: GenerationKind, expansion: ExpansionMode? = nil) {
        switch kind {
        case .opening, .turn, .rewrite: self = .scene
        case .world: self = .world
        case .revision: self = .revision
        case .page: self = .page
        case .expansion:
            switch expansion {
            case .broaden: self = .broaden
            case .deepen, .focus: self = .deepen
            case nil: return nil
            }
        case .suggestions: self = .suggestions
        case .interlude: self = .interlude
        }
    }

    var label: String {
        switch self {
        case .scene: "本編"
        case .world: "世界の新規作成"
        case .revision: "世界全体の修正案"
        case .page: "ページの修正案"
        case .broaden: "世界を広げる"
        case .deepen: "深掘りする"
        case .suggestions: "台詞・行動の候補"
        case .interlude: "仲間の幕間"
        }
    }

    var materials: String {
        switch self {
        case .scene: "入力、設定、履歴、非公開記録、検索・ダイス・再試行の内容"
        case .world: "世界のアイデア、規模や暦の指定"
        case .revision: "編集中の設定集と修正の希望"
        case .page: "編集中の設定集、対象ページと修正の希望"
        case .broaden: "編集中の設定集と直近の場面"
        case .deepen: "編集中の設定集、直近の場面と対象の指定"
        case .suggestions: "現在の場面、設定、履歴、非公開記録"
        case .interlude: "視点人物、別行動と合流の日時、公開済みの報告"
        }
    }

    var focus: String {
        switch self {
        case .scene: "検索・確認・ダイスや抽選表の使い方と判定結果の反映、持ち物の受け渡し・装備、入出金の通貨と相手・代金の二重計上、数値・状態の対象や増減と公開範囲、設定・認識・予約・日時記録の要否、初回の検証エラーと再試行の結果を考慮します。"
        case .world: "世界のアイデアと必須項目、規模に応じた詳細度や暦の指定を両立できたか、設定集の出力形式は明確かを調べます。"
        case .revision: "世界全体の修正希望と維持する設定を区別できたか、修正案の形式は明確かを調べます。"
        case .page: "指定の1ページで変える部分と維持する種類・見出し・リンクを区別できたか、単一ページの出力形式を調べます。"
        case .broaden: "世界に新しい要素を加える際、新規ページと既存ページへの追記を使い分け、追記先や重複を特定できたかを調べます。"
        case .deepen: "深掘りの中心を指定・選定する条件、新規ページと追記の区別、追記先との関連や識別方法を調べます。"
        case .suggestions: "主人公が今選べる台詞・行動を、結果を決めずに複数提案するための資料と配列の形式を調べます。"
        case .interlude: "公開済みの報告から描ける事実と補ってよい描写の境界、視点や本文の制約を調べます。未公開の出来事を推測しません。"
        }
    }

    var success: GenerationCheck {
        switch self {
        case .world, .interlude, .scene: .saved
        case .revision, .page, .broaden, .deepen: .preview
        case .suggestions: .suggested
        }
    }
}
#endif
