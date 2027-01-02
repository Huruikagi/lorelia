import SwiftUI

struct ScheduleList: View {
    let rows: [PublicSchedule]
    let clock: Timeline

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("繰り返す予定", systemImage: "repeat")
                    .font(.subheadline.bold()).foregroundStyle(Color.pine)
                ForEach(rows.indices, id: \.self) { i in
                    if i > 0 { Divider() }
                    let schedule = rows[i]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(schedule.name).font(.body.weight(.medium))
                        Text(schedule.detail).font(.callout)
                        Text("\(schedule.cycle)　次回 \(clock.date(schedule.next))")
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}
