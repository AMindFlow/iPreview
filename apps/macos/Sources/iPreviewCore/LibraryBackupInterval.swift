import Foundation

package enum LibraryBackupInterval: String, Codable, CaseIterable, Sendable {
    case hour = "1h"
    case twoHours = "2h"
    case fourHours = "4h"
    case eightHours = "8h"
    case twelveHours = "12h"
    case twentyFourHours = "24h"
    case day = "1d"
    case threeDays = "3d"
    case fiveDays = "5d"
    case week = "7d"
    case twoWeeks = "14d"
    case month = "1mo"

    package func next(after last: Date, monthlyAnchorDay: Int?, calendar: Calendar = .backupCalendar) -> Date {
        switch self {
        case .hour: return last.addingTimeInterval(3_600)
        case .twoHours: return last.addingTimeInterval(7_200)
        case .fourHours: return last.addingTimeInterval(14_400)
        case .eightHours: return last.addingTimeInterval(28_800)
        case .twelveHours: return last.addingTimeInterval(43_200)
        case .twentyFourHours: return last.addingTimeInterval(86_400)
        case .day: return calendar.date(byAdding: .day, value: 1, to: last)!
        case .threeDays: return calendar.date(byAdding: .day, value: 3, to: last)!
        case .fiveDays: return calendar.date(byAdding: .day, value: 5, to: last)!
        case .week: return calendar.date(byAdding: .day, value: 7, to: last)!
        case .twoWeeks: return calendar.date(byAdding: .day, value: 14, to: last)!
        case .month:
            let nextMonth = calendar.date(byAdding: .month, value: 1, to: last)!
            let daysInMonth = calendar.range(of: .day, in: .month, for: nextMonth)!
            let nextDay = min(monthlyAnchorDay ?? calendar.component(.day, from: last), daysInMonth.count)
            let startOfMonth = calendar.dateInterval(of: .month, for: nextMonth)!.start
            let day = calendar.date(byAdding: .day, value: nextDay - 1, to: startOfMonth)!
            let time = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: last)
            let scheduled = calendar.date(bySettingHour: time.hour!, minute: time.minute!, second: time.second!,
                                          of: day, matchingPolicy: .nextTimePreservingSmallerComponents,
                                          repeatedTimePolicy: .first)!
            return scheduled.addingTimeInterval(Double(time.nanosecond!) / 1_000_000_000)
        }
    }
}

package extension Calendar {
    static var backupCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}
