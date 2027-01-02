import SwiftUI

extension PublicAttribute {
    var isWallet: Bool {
        if case .money = value { return true }
        return false
    }
}

extension WalletEntry: Identifiable {
    public var id: String { "\(turn)/\(sequence)" }

    func change(in currency: String) -> String {
        let sign = delta > 0 ? "+" : "−"
        return sign + delta.magnitude.formatted() + " " + currency
    }
}

struct WalletHistory: View {
    let wallet: PublicAttribute
    let history: SharedHistory
    let clock: Timeline
    @State private var entries: [WalletEntry]?
    @State private var failed = false

    private var key: String { history.attributeKey + "/" + wallet.id }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label(wallet.name, systemImage: "wallet.bifold")
                        .font(.subheadline.bold())
                    Text(wallet.value.formatted)
                        .font(.largeTitle.bold()).monospacedDigit()
                    Text(turnLabel(history.through) + " 時点の残高")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .foregroundStyle(Color.pine)
                .padding(.vertical, 6)
            }
            Section {
                if failed {
                    Text("入出金履歴を読み込めませんでした。").foregroundStyle(Color.warningText)
                } else if let entries, case .money(_, let currency) = wallet.value {
                    if entries.isEmpty { Text("まだ記録はありません。").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        NavigationLink {
                            SharedScene(history: history, turn: entry.turn)
                        } label: {
                            WalletEntryRow(entry: entry, currency: currency, date: clock.date(entry.at))
                        }
                    }
                } else { ProgressView() }
            } header: { Text("入出金の記録") }
              footer: { Text("記録を選ぶと、その場面の原文を読み返せます。") }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("入出金履歴").navigationBarTitleDisplayMode(.inline)
        .task(id: key) {
            failed = false
            entries = nil
            do {
                let rows = try await history.local.walletHistory(history.story, wallet: wallet.id, through: history.through)
                try Task.checkCancellation()
                entries = rows
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

private struct WalletEntryRow: View {
    let entry: WalletEntry
    let currency: String
    let date: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(date + "　" + turnLabel(entry.turn))
                .font(.caption).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(entry.note).fixedSize()
                    Spacer(minLength: 10)
                    amount.fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.note)
                    amount
                }
            }
            if !entry.opening {
                Text("残高 " + entry.balance.formatted() + " " + currency)
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .monospacedDigit().padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var amount: some View {
        Text(entry.opening ? entry.balance.formatted() + " " + currency : entry.change(in: currency))
            .fontWeight(.semibold)
            .foregroundStyle(entry.delta < 0 ? Color.primary : Color.pine)
    }
}
