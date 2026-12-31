import EraCore
import Foundation

enum When {
    static func time(_ m: Millis) -> String { m.date.formatted(clock) }
    /// "21:05" in Turkish, "9:05 PM" in English unless the iPhone counts to 24.
    private static var clock: Date.FormatStyle {
        Date.FormatStyle(locale: Language.formats).hour(Language.current == .tr ? .twoDigits(amPM: .omitted) : .defaultDigits(amPM: .abbreviated)).minute(.twoDigits)
    }

    static func day(_ d: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDate(d, inSameDayAs: now) { return String(localized: "Today") }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return String(localized: "Yesterday") }
        let style = Date.FormatStyle(locale: Language.formats).day().month(.wide)
        return d.formatted(calendar.isDate(d, equalTo: now, toGranularity: .year) ? style.weekday(.wide) : style.year())
    }

    /// As in any chat list: the time today, then "Yesterday", the weekday for a week, then the date.
    static func short(_ m: Millis, calendar: Calendar = .current, now: Date = .now) -> String {
        let d = m.date
        if calendar.isDate(d, inSameDayAs: now) { return time(m) }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return String(localized: "Yesterday") }
        let style = Date.FormatStyle(locale: Language.formats)
        if let week = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), d >= week, d < now { return d.formatted(style.weekday(.wide)) }
        return d.formatted(Language.current == .tr ? style.day(.twoDigits).month(.twoDigits).year() : style.day().month(.defaultDigits).year(.twoDigits))
    }

    /// "15.00'te", "Cuma 09.00'da", "at 3:00 PM", "on Friday at 9:00 AM", or with a date when the name of the day could mean today. The Mac writes its own lines the same way.
    static func moment(_ m: Millis, calendar: Calendar = .current, now: Millis = .now) -> String {
        let then = m.date, today = now.date
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: then)).day ?? 0
        var style = Date.FormatStyle(locale: Language.formats)
        style.timeZone = calendar.timeZone
        let day = then.formatted((0..<7).contains(days) ? style.weekday(.wide) : style.day().month(.wide))
        guard Language.current == .tr else {
            var clock = clock
            clock.timeZone = calendar.timeZone
            let time = then.formatted(clock)
            return calendar.isDate(then, inSameDayAs: today) ? String(localized: "at \(time)") : String(localized: "on \(day) at \(time)")
        }
        let (h, min) = (calendar.component(.hour, from: then), calendar.component(.minute, from: then))
        // The ending follows the number that is said last.
        let last = min == 0 ? h : min
        let ones = ["da", "de", "de", "te", "te", "te", "da", "de", "de", "da"], tens = ["da", "da", "de", "da", "ta", "de"]
        let time = String(format: "%02d.%02d'", h, min) + (last % 10 == 0 ? tens[last / 10] : ones[last % 10])
        return calendar.isDate(then, inSameDayAs: today) ? time : "\(day) \(time)"
    }
}
