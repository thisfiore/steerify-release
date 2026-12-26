import AppKit

/// Active users of the released app, counted without an ID (choice active-users-count A).
/// This Mac remembers the last day it was counted. When you use Steerify on a new day it tells the relay
/// "0.5.40, first time today (this week, this month)" and the relay adds 1 to those totals. Nothing else is sent:
/// no ID, no project, no name. Off in Settings → Behaviour → Privacy: nothing is sent at all.
/// Dev and Test copies never count. Test hook: STEERIFY_ACTIVE_URL=<relay> counts there, from any copy.
@MainActor
enum ActiveCount {
    static let key = "countActive"               // the switch, on by default
    private static let dayKey = "countActiveDay" // "2026-12-26" (UTC): the last day counted
    private static var sending = false
    private static var started = false

    private static var testURL: URL? { ProcessInfo.processInfo.environment["STEERIFY_ACTIVE_URL"].flatMap(URL.init(string:)) }
    private static var relay: URL? {
        if let testURL { return testURL }
        let released = Bundle.main.bundleIdentifier == TestLab.prodBundle && !AppUpdater.isDevBuild && !CommandLine.arguments.contains("--background")
        return released ? AppFeedback.relay : nil
    }

    static func start() {
        guard !started, relay != nil else { return }
        started = true
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { count() }
        }
        // Left open and in front past midnight, or offline the first time: look again every hour.
        let t = Timer(timeInterval: 3600, repeats: true) { _ in MainActor.assumeIsolated { if NSApp.isActive { count() } } }
        t.tolerance = 300
        RunLoop.main.add(t, forMode: .common)
        if NSApp.isActive || testURL != nil { count() }
    }

    static func count(now: Date = Date()) {
        guard let relay, !sending, Prefs.store.object(forKey: key) as? Bool ?? true else { return }
        let today = day(now), first = periods(last: Prefs.store.string(forKey: dayKey), today: today)
        guard !first.isEmpty, let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return }
        var req = URLRequest(url: relay.appendingPathComponent("v1/active"), timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("Steerify", forHTTPHeaderField: "user-agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["v": v, "first": first])
        sending = true
        Task {
            let code = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode
            if code == 204 { Prefs.store.set(today, forKey: dayKey) }   // not counted (offline, relay down): tried again later
            sending = false
        }
    }

    /// What this use is the first of, given the last day counted. Days are UTC, weeks start on Monday, like the relay's.
    nonisolated static func periods(last: String?, today: String) -> [String] {
        guard let last, let a = date(last), let b = date(today) else { return ["day", "week", "month"] }
        guard b > a else { return [] }           // same day, or the clock went back
        let c = calendar
        var out = ["day"]
        if c.dateComponents([.yearForWeekOfYear, .weekOfYear], from: a) != c.dateComponents([.yearForWeekOfYear, .weekOfYear], from: b) { out.append("week") }
        if last.prefix(7) != today.prefix(7) { out.append("month") }
        return out
    }

    private nonisolated static var calendar: Calendar {
        var c = Calendar(identifier: .iso8601); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }
    private nonisolated static func day(_ d: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    private nonisolated static func date(_ s: String) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        return p.count == 3 ? calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
    }
}
