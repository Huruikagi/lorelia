import SwiftUI

extension SharedHistory {
    var attributeKey: String { story.revision + "/" + String(through) }
}

// A record's before/after picker and page links can change the cutoff while
// the previous query is in flight. Never display that result in the new view.
struct AttributeSource: DynamicProperty {
    @State private var key: String?
    @State private var items: [PublicAttribute] = []
    @State private var snapshot: ScheduleSnapshot?
    @State private var failed = false

    func rows(_ history: SharedHistory?) -> [PublicAttribute] {
        key == history?.attributeKey ? items : []
    }

    func schedules(_ history: SharedHistory?) -> ScheduleSnapshot? {
        key == history?.attributeKey ? snapshot : nil
    }

    func hasError(_ history: SharedHistory?) -> Bool {
        key == history?.attributeKey && failed
    }

    @MainActor func load(_ history: SharedHistory?) async {
        guard let history else { key = nil; items = []; snapshot = nil; failed = false; return }
        do {
            let result = try await history.local.attributes(history.story, through: history.through)
            let records = try await history.local.schedules(history.story, through: history.through)
            try Task.checkCancellation()
            items = result
            snapshot = records
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            items = []
            snapshot = nil
            failed = true
        }
        key = history.attributeKey
    }
}

extension AttributeValue {
    var formatted: String {
        switch self {
        case .state(let label, _): label
        case .money(let amount, let currency): amount.formatted() + " " + currency
        case .number(let amount, let unit, _, let upper):
            amount.formatted() + (upper.map { " / " + $0.formatted() } ?? "") + (unit.isEmpty ? "" : " " + unit)
        }
    }

    var fraction: Double? {
        guard case .number(let amount, _, let lower, let upper) = self, let upper else { return nil }
        let start = Double(lower ?? 0)
        guard Double(upper) > start, Double(amount) >= start else { return nil }
        return (Double(amount) - start) / (Double(upper) - start)
    }
}

struct AttributeRow: View {
    let item: PublicAttribute
    var owner: String?
    var showChange = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let owner { Text(owner).font(.caption).foregroundStyle(.secondary) }
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(item.name).fixedSize()
                    Spacer(minLength: 12)
                    value.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                    value
                }
            }
            if let fraction = item.value.fraction {
                ProgressView(value: fraction).tint(.pine).accessibilityHidden(true)
            }
        }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var value: some View {
        HStack(spacing: 6) {
            if showChange && item.changed {
                if let previous = item.previous {
                    Text(previous.formatted).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("新規").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(item.value.formatted).fontWeight(.semibold).foregroundStyle(Color.pine)
        }.monospacedDigit()
    }
}

struct PageAttributes: View {
    let rows: [PublicAttribute]
    let history: SharedHistory?
    let clock: Timeline

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows, id: \.id) { row in
                    if row.id != rows.first?.id { Divider() }
                    if row.isWallet, let history {
                        NavigationLink {
                            WalletHistory(wallet: row, history: history, clock: clock)
                        } label: {
                            HStack {
                                AttributeRow(item: row)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain).accessibilityHint("入出金履歴を開きます")
                    } else {
                        AttributeRow(item: row)
                    }
                }
            }.padding(16).background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}
