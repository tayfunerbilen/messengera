import EraCore
import Foundation

enum When {
    private static let tr = Locale(identifier: "tr_TR")

    static func time(_ m: Millis) -> String { m.date.formatted(Date.FormatStyle(locale: tr).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }

    static func day(_ d: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDate(d, inSameDayAs: now) { return "Bugün" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Dün" }
        let style = Date.FormatStyle(locale: tr).day().month(.wide)
        return d.formatted(calendar.isDate(d, equalTo: now, toGranularity: .year) ? style.weekday(.wide) : style.year())
    }

    /// As in any chat list: the time today, then "Dün", the weekday for a week, then the date.
    static func short(_ m: Millis, calendar: Calendar = .current, now: Date = .now) -> String {
        let d = m.date
        if calendar.isDate(d, inSameDayAs: now) { return time(m) }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Dün" }
        let style = Date.FormatStyle(locale: tr)
        if let week = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), d >= week, d < now { return d.formatted(style.weekday(.wide)) }
        return d.formatted(style.day(.twoDigits).month(.twoDigits).year())
    }
}
