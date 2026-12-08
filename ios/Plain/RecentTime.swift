import Foundation

func recentTime(_ seconds:Double,now:Date=Date(),calendar:Calendar = .current,locale:Locale = .current) -> String {
    let date=Date(timeIntervalSince1970:seconds)
    let days=calendar.dateComponents([.day],from:calendar.startOfDay(for:date),to:calendar.startOfDay(for:now)).day ?? 0
    let formatter=DateFormatter()
    formatter.calendar=calendar;formatter.locale=locale;formatter.timeZone=calendar.timeZone
    if days == 0 {
        formatter.dateStyle = .none;formatter.timeStyle = .short
    } else if days == 1 {
        return String(localized:"Yesterday")
    } else if (2..<7).contains(days) {
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
    } else {
        formatter.setLocalizedDateFormatFromTemplate(calendar.component(.year,from:date) == calendar.component(.year,from:now) ? "dMMM" : "dMMMyyyy")
    }
    return formatter.string(from:date)
}
