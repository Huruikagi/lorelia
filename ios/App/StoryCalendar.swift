import SwiftUI

// Story years can precede the device calendar's Gregorian cutover.
struct CalendarCursor: Equatable {
    let year: Int
    let month: Int
    var day: Int

    init(at: String) {
        year = Int(at.prefix(4)) ?? 1
        month = Int(at.dropFirst(5).prefix(2)) ?? 1
        day = Int(at.dropFirst(8).prefix(2)) ?? 1
    }

    var key: String { String(format: "%04d-%02d", year, month) }
    var date: String { key + String(format: "-%02d", day) }

    func shifted(_ months: Int) -> Self? {
        let index = (year - 1) * 12 + month - 1 + months
        guard (0..<(9999 * 12)).contains(index) else { return nil }
        return Self(at: String(format: "%04d-%02d-01", index / 12 + 1, index % 12 + 1))
    }
}

private extension CalendarKind {
    var label: String {
        switch self {
        case .scene: "場面"
        case .scheduled: "予定"
        case .deadline: "期限"
        case .rule: "ルール"
        }
    }

    var tint: Color {
        switch self {
        case .scene: .pine
        case .scheduled, .deadline: .orange
        case .rule: .indigo
        }
    }

    var symbol: String {
        switch self {
        case .scene: "text.book.closed"
        case .scheduled: "clock"
        case .deadline: "flag"
        case .rule: "scroll"
        }
    }
}

struct StoryCalendar: View {
    let book: Book
    let local: LocalStory
    let revision: String
    let clock: Timeline
    private let today: CalendarCursor
    @State private var cursor: CalendarCursor
    @State private var month: StoryMonth?
    @State private var readings: [UInt32: [Interlude]] = [:]
    @State private var failed = false
    @State private var retry = 0

    init(book: Book, local: LocalStory, revision: String, clock: Timeline) {
        self.book = book
        self.local = local
        self.revision = revision
        self.clock = clock
        today = CalendarCursor(at: clock.at)
        _cursor = State(initialValue: today)
    }

    private func move(_ goal: CalendarCursor?) {
        guard let goal else { return }
        if goal.key != cursor.key { month = nil }
        cursor = goal
    }

    private func arrow(_ delta: Int, symbol: String, label: String) -> some View {
        Button { move(cursor.shifted(delta)) } label: {
            Image(systemName: symbol).frame(width: 38, height: 44).contentShape(Rectangle())
        }.disabled(cursor.shifted(delta) == nil).accessibilityLabel(label)
    }

    private var heading: some View {
        HStack(spacing: 0) {
            arrow(-12, symbol: "chevron.left.2", label: "前年")
            arrow(-1, symbol: "chevron.left", label: "前月")
            Text(clock.era + String(cursor.year) + "年" + String(cursor.month) + "月")
                .font(.headline).multilineTextAlignment(.center).frame(maxWidth: .infinity)
            arrow(1, symbol: "chevron.right", label: "翌月")
            arrow(12, symbol: "chevron.right.2", label: "翌年")
        }
    }

    private func dayCell(_ day: Int, entries: [CalendarEntry]) -> some View {
        let selected = cursor.day == day
        let current = cursor.key == today.key && day == today.day
        let kinds = [CalendarKind.scene, .scheduled, .deadline, .rule].filter { kind in
            entries.contains { $0.kind == kind }
        }
        let dots = kinds.filter { $0 != .deadline || !kinds.contains(.scheduled) }
        return Button { cursor.day = day } label: {
            VStack(spacing: 2) {
                Text(String(day)).font(.body.monospacedDigit()).fontWeight(current || selected ? .bold : .regular)
                    .foregroundStyle(selected ? Color.onAccent : Color.primary)
                    .frame(minWidth: 32, minHeight: 32)
                    .background { if selected { Circle().fill(Color.pine) } }
                    .overlay { if current && !selected { Circle().stroke(Color.pine, lineWidth: 1.5) } }
                HStack(spacing: 3) {
                    ForEach(dots, id: \.self) { kind in
                        Circle().fill(kind.tint).frame(width: 6, height: 6)
                    }
                }.frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day)日" + (current ? "、作中の今日" : ""))
        .accessibilityValue(kinds.map(\.label).joined(separator: "、"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func grid(_ data: StoryMonth, days: [Int: [CalendarEntry]]) -> some View {
        let offset = Int(data.sundayOffset)
        return VStack(spacing: 9) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
                ForEach(["日","月","火","水","木","金","土"], id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(0..<(offset + Int(data.days)), id: \.self) { index in
                    if index < offset {
                        Color.clear.accessibilityHidden(true)
                    } else {
                        let day = index - offset + 1
                        dayCell(day, entries: days[day] ?? [])
                    }
                }
            }
            Divider()
            HStack(spacing: 14) {
                ForEach([CalendarKind.scene, .scheduled, .rule], id: \.self) { kind in
                    HStack(spacing: 5) {
                        Circle().fill(kind.tint).frame(width: 7, height: 7)
                        Text(kind == .scheduled ? "予定・期限" : kind.label)
                    }
                }
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 14).padding(.horizontal, 6)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private func item(_ entry: CalendarEntry, link: Bool, advance: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entry.kind.symbol).foregroundStyle(entry.kind.tint)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(entry.turn.map(turnLabel) ?? entry.kind.label).bold()
                    if entry.at.count > 10 { Text(String(entry.at.suffix(5))).monospacedDigit() }
                }.font(.caption).foregroundStyle(.secondary)
                Text(entry.title).foregroundStyle(.primary).multilineTextAlignment(.leading).lineSpacing(3)
            }
            Spacer(minLength: 0)
            if advance {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color.pine)
            } else if link {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private func entries(_ list: [CalendarEntry]) -> some View {
        HStack {
            Text("\(cursor.month)月\(cursor.day)日").font(.headline)
            if cursor == today { Text("今日").font(.caption.bold()).foregroundStyle(Color.pine) }
            Spacer()
            if cursor.date > today.date {
                NavigationLink(value: JournalRoute.advance(cursor.date + " 07:00")) {
                    Label("この日まで進める", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
        }.padding(.top, 6)
        if list.isEmpty {
            Text("この日の記録はありません。").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(list.indices, id: \.self) { i in
            let entry = list[i]
            if let turn = entry.turn {
                NavigationLink(value: JournalRoute.scene(turn)) { item(entry, link: true) }.buttonStyle(.plain)
                if let items = readings[turn] {
                    InterludeLinks(book: book, revision: revision, items: items, showReport: true)
                }
            } else if let thread = entry.thread {
                NavigationLink(value: JournalRoute.timeline(thread)) { item(entry, link: true) }.buttonStyle(.plain)
            } else if entry.at > clock.at {
                NavigationLink(value: JournalRoute.advance(entry.at)) {
                    item(entry, link: true, advance: true)
                }.buttonStyle(.plain).accessibilityHint("この時刻まで進める下書きを作ります")
            } else {
                item(entry, link: false)
            }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                Button { move(today) } label: {
                    HStack {
                        Label(clock.date(clock.at), systemImage: "clock")
                        Spacer()
                        if cursor != today { Text("今日に戻る") }
                    }.contentShape(Rectangle())
                }.font(.footnote.monospacedDigit()).frame(minHeight: 36)
                heading
                if let month {
                    let days = Dictionary(grouping: month.entries) { Int($0.at.dropFirst(8).prefix(2)) ?? 0 }
                    grid(month, days: days)
                    entries(days[cursor.day] ?? [])
                    ScheduleList(rows: month.schedules, clock: clock)
                } else if failed {
                    Button("カレンダーを再読み込み") { retry += 1 }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 250)
                }
            }.padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(Color.paper)
        .navigationTitle("作中カレンダー").navigationBarTitleDisplayMode(.inline)
        .task(id: "\(revision)/\(cursor.key)/\(retry)") {
            failed = false
            do {
                let result = try await local.calendar(revision: revision, year: cursor.year, month: cursor.month)
                let turns = result.entries.compactMap(\.turn)
                var items: [Interlude] = []
                if let first = turns.min(), let last = turns.max() {
                    items = try await local.interludes(revision, first: first, through: last)
                }
                try Task.checkCancellation()
                readings = Dictionary(grouping: items, by: \.turn)
                month = result
            } catch {
                if !Task.isCancelled { month = nil; failed = true }
            }
        }
    }
}
