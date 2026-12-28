import SwiftUI

/// Your photos on a calendar, newest month first. Each day shows a photo from that day.
struct CalendarPage: View {
    let open: (String, [Library.Item]) -> Void
    @Environment(Library.self) private var library

    var body: some View {
        let years = library.months.map { Calendar.current.component(.year, from: $0.month) }.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } }
        ScrollViewReader { page in
            VStack(alignment: .leading, spacing: 18) {
                if years.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(years, id: \.self) { year in
                                Button(String(year)) {
                                    let first = library.months.first { Calendar.current.component(.year, from: $0.month) == year }
                                    // A little below the top, to clear the clock.
                                    if let first { withAnimation { page.scrollTo(first.month, anchor: UnitPoint(x: 0.5, y: 0.15)) } }
                                }
                                .font(.system(.subheadline, weight: .heavy)).foregroundStyle(Theme.ink)
                                .padding(.horizontal, 16).frame(minHeight: 44).background(Theme.card, in: Capsule())
                                .accessibilityLabel("Go to \(String(year))")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.horizontal, -16)
                }
                LazyVStack(spacing: 14) {
                    ForEach(library.months, id: \.month) { MonthCard(month: $0.month, items: $0.items, open: open).id($0.month) }
                }
            }
        }
    }
}

private struct MonthCard: View {
    let month: Date
    let items: [Library.Item]
    let open: (String, [Library.Item]) -> Void
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let calendar = Calendar.current
        let days = Dictionary(grouping: items.filter { $0.day != nil }) { $0.day! }
        let busiest = days.count > 1 ? days.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key : nil
        let name = month.formatted(.dateTime.month(.wide).year())
        VStack(alignment: .leading, spacing: 10) {
            Button { open(name, items) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(Theme.display(.title2))
                        Text(items.count.of("item") + (busiest.map { ", most on \($0.formatted(.dateTime.weekday(.wide).day()))" } ?? ""))
                            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.quiet)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(Theme.accent)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole month")

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { Text($1).font(.caption2.weight(.heavy)).foregroundStyle(Theme.quiet).accessibilityHidden(true) }
                ForEach(0..<blanks, id: \.self) { _ in Color.clear.aspectRatio(1, contentMode: .fit).accessibilityHidden(true) }
                ForEach(calendar.range(of: .day, in: .month, for: month) ?? 1..<1, id: \.self) { number in
                    if let day = calendar.date(byAdding: .day, value: number - 1, to: month) {
                        DayCell(number: number, day: day, items: days[calendar.startOfDay(for: day)] ?? [], isBusiest: busiest == calendar.startOfDay(for: day), open: open)
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge) // seven have to fit across
        }
        .cardStyle()
    }

    private var weekdays: [String] {
        let calendar = Calendar.current, names = calendar.veryShortStandaloneWeekdaySymbols, first = calendar.firstWeekday - 1
        return Array(names[first...] + names[..<first])
    }

    private var blanks: Int {
        let calendar = Calendar.current
        return (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
    }
}

private struct DayCell: View {
    let number: Int
    let day: Date
    let items: [Library.Item]
    /// The day with the most photos gets the rope.
    let isBusiest: Bool
    let open: (String, [Library.Item]) -> Void

    var body: some View {
        if let first = items.first {
            Button { open(day.formatted(date: .long, time: .omitted), items) } label: {
                AssetThumbnail(assetID: first.id, side: 180)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom) }
                    .overlay(alignment: .bottom) { Text(number.formatted()).font(.system(size: 14, weight: .black)).foregroundStyle(.white).padding(.bottom, isBusiest ? 6 : 3) }
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .overlay { if isBusiest { RoundedRectangle(cornerRadius: 9).rope(4, stitch: Theme.card).padding(2) } }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(day.formatted(date: .long, time: .omitted)), \(items.count.of("item"))")
        } else {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { Text(number.formatted()).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.quiet) }
                .accessibilityHidden(true)
        }
    }
}
