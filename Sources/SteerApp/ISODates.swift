import Foundation
import os

/// ISO dates as the board writes them ("…T…Z", with or without fractions, or git's "…+01:00"), parsed once per string.
/// ICU parsing costs ~0.1 ms a date; the board redraws with hundreds of the same dates on every app change.
enum ISODates {
    private static let cache = OSAllocatedUnfairLock(initialState: [String: Date?]())
    private static let frac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let plain = ISO8601DateFormatter()
    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()
    private static let parseLock = NSLock()   // the formatters are not safe across threads

    /// Full ISO date (with or without fractions); `dayOnly` also accepts "2026-11-25…" by its first 10 characters.
    static func parse(_ s: String?, dayOnly: Bool = false) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let key = dayOnly ? "d|" + s : s
        if let hit = cache.withLock({ $0[key] }) { return hit }
        parseLock.lock()
        var d = frac.date(from: s) ?? plain.date(from: s)
        if d == nil, dayOnly { d = day.date(from: String(s.prefix(10))) }
        parseLock.unlock()
        let found = d
        cache.withLock { c in
            if c.count > 20_000 { c.removeAll(keepingCapacity: true) }
            c[key] = .some(found)
        }
        return d
    }
}
