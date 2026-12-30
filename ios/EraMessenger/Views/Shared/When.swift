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

    /// "15.00'te", "Cuma 09.00'da", or with a date when the name of the day could mean today. The Mac writes its own lines the same way.
    static func moment(_ m: Millis, calendar: Calendar = .current, now: Millis = .now) -> String {
        let then = m.date, today = now.date
        let (h, min) = (calendar.component(.hour, from: then), calendar.component(.minute, from: then))
        // The ending follows the number that is said last.
        let last = min == 0 ? h : min
        let ones = ["da", "de", "de", "te", "te", "te", "da", "de", "de", "da"], tens = ["da", "da", "de", "da", "ta", "de"]
        let time = String(format: "%02d.%02d'", h, min) + (last % 10 == 0 ? tens[last / 10] : ones[last % 10])
        if calendar.isDate(then, inSameDayAs: today) { return time }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: then)).day ?? 0
        var style = Date.FormatStyle(locale: tr)
        style.timeZone = calendar.timeZone
        return "\(then.formatted((0..<7).contains(days) ? style.weekday(.wide) : style.day().month(.wide))) \(time)"
    }
}
