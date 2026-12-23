// SPDX-License-Identifier: Apache-2.0

import Foundation

extension CalendarDay {
    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c
    }

    /// The day the wall clock shows at `date`
    public init(_ date: Date, in timeZone: TimeZone = .current) {
        let c = Self.calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        self = CalendarDay(String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!))!
    }

    public func midnight(in timeZone: TimeZone = .current) -> Date {
        Self.calendar(timeZone).date(from: DateComponents(year: year, month: month, day: day))!
    }

    public func adding(_ days: Int) -> CalendarDay {
        CalendarDay(midnight(in: .gmt) + Double(days) * 86_400, in: .gmt)
    }

    /// `Friday`, in English for every locale, because it goes into prompts
    public var weekday: String {
        let n = Self.calendar(.gmt).component(.weekday, from: midnight(in: .gmt))
        return ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][n - 1]
    }
}
