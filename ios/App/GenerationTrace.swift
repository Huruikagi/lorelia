import SwiftUI

extension Detail {
    var pageRange: ClosedRange<Int> {
        switch self {
        case .quick: 2...3
        case .rich: 4...7
        case .deep: 8...12
        }
    }

    var estimate: String {
        let name = self == .deep ? "とことん" : self == .quick ? "手軽に" : "じっくり"
        return "\(name)　目安 \(pageRange.lowerBound)〜\(pageRange.upperBound)ページ"
    }

    func progressUnits(pages: Int, partialBytes: Int = 0) -> Int64 {
        let middle = Double(pageRange.lowerBound + pageRange.upperBound) / 2
        let chunks = Double(partialBytes / 256)
        let page = Double(pages) + chunks / (chunks + 5)
        // The midpoint is a guide, not a known total. Keep space for extra
        // pages, validation (930) and saving (970) before completion (1000).
        let ratio = page / middle
        let fraction = ratio <= 1 ? 0.76 * ratio : 0.76 + 0.14 * (1 - 1 / (1 + 3 * (ratio - 1)))
        return 10 + Int64(890 * fraction)
    }
}

// Only the latest operation's technical status is kept locally. Never
// include prompts, responses, titles of worlds, credentials, or URLs.
struct GenerationTrace: Codable {
    let operation: String
    let estimate: String?
    let started: Date
    var background: Date?
    var continuation = "未要求"
    var progressUpdates = 0
    var lastProgress: Date?
    var pages = 0
    var stage = "準備中"
    var result = "終了記録なし"
    var ended: Date?
}

struct GenerationDiagnostics: View {
    let trace: GenerationTrace?

    var body: some View {
        List {
            if let trace {
                Section("直近の処理") {
                    Text(trace.operation).font(.headline)
                    if let estimate = trace.estimate { Text(estimate) }
                    LabeledContent("開始", value: time(trace.started))
                    LabeledContent("アプリを離れた時刻", value: trace.background.map(time) ?? "なし")
                    LabeledContent("継続処理", value: trace.continuation)
                    LabeledContent("iOSへの進捗更新", value: "\(trace.progressUpdates)回")
                }
                Section {
                    LabeledContent("最後の段階", value: trace.stage)
                    if trace.estimate != nil {
                        LabeledContent("完成した設定", value: "\(trace.pages)ページ")
                    }
                    LabeledContent("最後の進捗", value: trace.lastProgress.map(time) ?? "なし")
                    LabeledContent("終了", value: trace.ended.map(time) ?? "不明")
                    Text(trace.result).font(.headline).foregroundStyle(Color.pine)
                } footer: {
                    Text("この端末に直近1件の処理状況だけを残します。入力や物語の内容は含みません。終了記録がない場合は、アプリが途中で終了した可能性があります。")
                }
            } else {
                Text("まだ生成の記録がありません。")
            }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("直近の生成状況")
    }

    private func time(_ value: Date) -> String {
        value.formatted(date: .omitted, time: .standard)
    }
}
