import SwiftUI
import AppKit

// Claude usage in the top bar (request r261221-124724, choice usage-where: A, with the note "where we are in a standard
// week, like Cowork: over or not, expected to finish before the reset or not").
//
// Everything comes from files on this Mac (requirement usage-local), nothing is sent anywhere:
// - the weekly limit: Claude Code gives status-line scripts `rate_limits` (7-day and 5-hour: % used + reset time).
//   Steerify's sessions load a tiny status line (SessionHooks, limits.sh) that keeps the last one in usage/limits.json.
//   The Claude app also saves a few readings (plan-usage-history.json, % only): they fill the gaps (Cowork use).
// - the history of the week: Steerify keeps its own readings (usage/history.json); the Claude app keeps only 20.
// - tokens per day: every Claude Code transcript (~/.claude/projects) and Cowork session (audit.jsonl) records each
//   reply's tokens; each reply is counted once (by message id).

/// The plan's limits at one moment.
struct PlanLimits: Equatable {
    var week: Double            // % of the 7-day limit used
    var weekReset: Date?        // when the 7-day window ends
    var session: Double?        // % of the 5-hour limit, when Claude Code gave one
    var sessionReset: Date?
    var at: Date                // when this reading was taken
    var source: String          // "Claude Code" | "the Claude app"
}

/// Where the week stands against a steady week (the straight line from 0 % at the start to 100 % at the reset).
struct WeekPace: Equatable {
    enum Verdict: Equatable { case under, onPace, ahead, out }
    let start: Date, reset: Date
    let used: Double            // %
    let expected: Double        // % a steady week would have used by now
    let verdict: Verdict
    let runsOut: Date?          // at this week's rate, when 100 % is reached (only if before the reset)
    let atReset: Double         // at this week's rate, the % at the reset
    let hasRate: Bool           // 12 h or more into the week: the rate says where it leads

    static let week: TimeInterval = 7 * 86400

    static func of(used: Double, reset: Date, now: Date = Date()) -> WeekPace {
        let start = reset.addingTimeInterval(-week)
        let elapsed = min(max(now.timeIntervalSince(start), 0), week)
        let expected = elapsed / week * 100
        // Too early in the week (under 12 h) for a fair rate: no projection, the verdict only from the numbers.
        let rate = elapsed > 12 * 3600 ? used / elapsed : 0
        let atReset = rate > 0 ? rate * week : used
        var runsOut: Date? = nil
        if rate > 0, used < 100 {
            let t = start.addingTimeInterval(100 / rate)
            if t < reset { runsOut = t }
        }
        // A few hours in, a few points over the line say little: a wider margin until the rate counts.
        let margin: Double = rate > 0 ? 5 : 15
        let v: Verdict = used >= 100 ? .out : used - expected > margin ? .ahead : used - expected < -margin ? .under : .onPace
        return WeekPace(start: start, reset: reset, used: used, expected: expected, verdict: v, runsOut: runsOut, atReset: atReset, hasRate: rate > 0)
    }

    var label: String {
        switch verdict { case .under: "Under pace"; case .onPace: "On pace"; case .ahead: "Ahead of pace"; case .out: "Limit reached" }
    }
    var color: Color {
        switch verdict { case .under: Brand.green; case .onPace: Brand.ink; case .ahead: Brand.amber; case .out: Brand.red }
    }
    /// One line: will it last until the reset?
    var sentence: String {
        if verdict == .out { return "The weekly limit is used up until \(PlanUsage.when(reset))." }
        if let r = runsOut {
            let early = reset.timeIntervalSince(r)
            let gap = early >= 86400 ? "\(Int((early / 86400).rounded())) day\(early >= 1.5 * 86400 ? "s" : "") before the reset" : "\(max(1, Int((early / 3600).rounded()))) h before the reset"
            return "At this rate it runs out \(PlanUsage.when(r)), \(gap)."
        }
        if !hasRate { return "Early in the week: too soon to say where this rate leads." }
        return "At this rate you end the week near \(Int(min(atReset, 100).rounded()))%: it lasts."
    }
}

struct UsageSample: Codable, Equatable { let t: Double; let w: Double }   // seconds since 1970, weekly %

/// Output tokens of one day, per product.
struct DayTokens: Equatable { var code = 0; var cowork = 0; var total: Int { code + cowork } }

@MainActor
final class PlanUsage: ObservableObject {
    static let shared = PlanUsage()

    @Published private(set) var limits: PlanLimits?
    @Published private(set) var samples: [UsageSample] = []       // every reading Steerify knows, oldest first
    @Published private(set) var days: [String: DayTokens] = [:]    // "2026-12-05" → tokens
    @Published private(set) var scanned: Date?
    @Published private(set) var scanning = false
    /// The panel under the chip is open (also from `steerify://usage`).
    @Published var panelOpen = false

    private var timer: Timer?
    private var started = false
    private var notBefore = Date.distantFuture

    nonisolated static var dir: URL { ProjectStore.dir.appendingPathComponent("usage", isDirectory: true) }
    nonisolated static var limitsFile: URL { dir.appendingPathComponent("limits.json") }
    nonisolated static var historyFile: URL { dir.appendingPathComponent("history.json") }
    nonisolated static var appHistory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
    }

    /// Starts reading (idempotent): the limits every 30 s (two small files), the tokens every 15 min and when opened.
    func start() {
        guard !started else { return }
        started = true
        if CommandLine.arguments.contains("--usage-demo") { demo(); return }
        samples = Self.loadHistory()
        refreshLimits()
        // The token count reads many files: not while the app starts up (it would compete with the first scrolls and
        // switches). 45 s later, or at once when the panel opens or a picture is asked for.
        let quiet: TimeInterval = CommandLine.arguments.contains("--usage-shot") ? 0 : 45
        notBefore = Date().addingTimeInterval(quiet)
        DispatchQueue.main.asyncAfter(deadline: .now() + quiet) { [weak self] in self?.scanTokens() }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshLimits()
                if Date() > self.notBefore, (self.scanned.map { Date().timeIntervalSince($0) > 900 } ?? true) { self.scanTokens() }
            }
        }
    }

    /// The panel opened: fresh numbers (tokens at most every 2 min).
    func opened() {
        refreshLimits()
        if (scanned.map { Date().timeIntervalSince($0) > 120 } ?? true) { scanTokens() }
    }

    /// Where the week stands, worked out with each reading (every 30 s), not at each redraw of the top bar.
    @Published private(set) var pace: WeekPace?
    /// The chip's tooltip, made with the pace.
    @Published private(set) var chipHelp = ""

    private func updatePace() {
        let p = limits.flatMap { l in l.weekReset.map { WeekPace.of(used: l.week, reset: $0) } }
        let help = limits.map { l in p.map { "Claude weekly limit: \(Int(l.week.rounded()))% used · \($0.label.lowercased()) · resets \(PlanUsage.when($0.reset))" }
            ?? "Claude weekly limit: \(Int(l.week.rounded()))% used" } ?? ""
        if p != pace { pace = p }
        if help != chipHelp { chipHelp = help }
    }

    // MARK: limits

    func refreshLimits() {
        let now = Date()
        var mine = Self.readStatusLine()
        let app = Self.readAppHistory()
        // The window: Claude Code's reset time; once it has passed, the next one is a week later (same hour).
        var reset = mine?.weekReset
        while let r = reset, r <= now { reset = r.addingTimeInterval(WeekPace.week) }
        let start = reset?.addingTimeInterval(-WeekPace.week)
        // Readings from both sources, newest wins; a reading from before this window says nothing about it (0 %).
        var latest: (Date, Double, String)? = mine.map { ($0.at, $0.week, "Claude Code") }
        if let a = app.last, latest.map({ a.0 > $0.0 }) ?? true { latest = (a.0, a.1, "the Claude app") }
        guard var (at, week, source) = latest else { limits = nil; updatePace(); return }
        if let s = start, at < s { week = 0; at = s; source = "a new week" }
        if mine != nil, mine!.weekReset != reset { mine!.session = nil }   // the 5-hour reading belongs to the old window
        let l = PlanLimits(week: week, weekReset: reset, session: mine?.sessionReset.map { $0 > now } == true ? mine?.session : nil,
                           sessionReset: mine?.sessionReset, at: at, source: source)
        if l != limits { limits = l }
        updatePace()
        // Keep the history: Steerify's own readings + the Claude app's (it keeps only the last 20).
        var all = samples
        let known = Set(all.map { Int($0.t) })
        var added = false
        for s in app.map({ UsageSample(t: $0.0.timeIntervalSince1970, w: $0.1) }) + (mine.map { [UsageSample(t: $0.at.timeIntervalSince1970, w: $0.week)] } ?? [])
        where !known.contains(Int(s.t)) {
            // A repeat of the same % right after the last one adds nothing.
            if let last = all.last(where: { $0.t < s.t }), last.w == s.w, s.t - last.t < 3600 { continue }
            all.append(s); added = true
        }
        if added {
            all.sort { $0.t < $1.t }
            let keep = now.timeIntervalSince1970 - 70 * 86400
            all.removeAll { $0.t < keep }
            samples = all
            Self.saveHistory(all)
        }
    }

    /// This window's readings, with 0 % at its start.
    var weekSamples: [UsageSample] {
        guard let p = pace else { return [] }
        let s = p.start.timeIntervalSince1970
        return [UsageSample(t: s, w: 0)] + samples.filter { $0.t > s && $0.t <= Date().timeIntervalSince1970 }
    }

    /// Steerify's status line copy (limits.sh): the last `rate_limits` Claude Code gave.
    nonisolated static func readStatusLine() -> PlanLimits? {
        guard let d = try? Data(contentsOf: limitsFile),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let rl = o["rate_limits"] as? [String: Any],
              let wk = rl["seven_day"] as? [String: Any], let used = (wk["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
        let at = (try? FileManager.default.attributesOfItem(atPath: limitsFile.path)[.modificationDate] as? Date) ?? Date()
        let date = { (v: Any?) in (v as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }
        let fh = rl["five_hour"] as? [String: Any]
        return PlanLimits(week: used, weekReset: date(wk["resets_at"]), session: (fh?["used_percentage"] as? NSNumber)?.doubleValue,
                          sessionReset: date(fh?["resets_at"]), at: at, source: "Claude Code")
    }

    /// The Claude app's own readings of the weekly limit (`sd`), oldest first.
    nonisolated static func readAppHistory() -> [(Date, Double)] {
        guard let d = try? Data(contentsOf: appHistory),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = o["samples"] as? [[String: Any]] else { return [] }
        return s.compactMap { x in
            guard let t = (x["t"] as? NSNumber)?.doubleValue, let u = x["u"] as? [String: Any],
                  let sd = (u["sd"] as? NSNumber)?.doubleValue else { return nil }
            return (Date(timeIntervalSince1970: t / 1000), sd)
        }.sorted { $0.0 < $1.0 }
    }

    nonisolated static func loadHistory() -> [UsageSample] {
        guard let d = try? Data(contentsOf: historyFile) else { return [] }
        return (try? JSONDecoder().decode([UsageSample].self, from: d)) ?? []
    }
    nonisolated static func saveHistory(_ s: [UsageSample]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: historyFile, options: .atomic) }
    }

    // MARK: tokens

    func scanTokens() {
        guard !scanning else { return }
        scanning = true
        Task.detached(priority: .utility) {
            let r = TokenScan.shared.run()
            await MainActor.run {
                self.days = r
                self.scanned = Date()
                self.scanning = false
            }
        }
    }

    // MARK: text

    /// Formatters are slow to make: one per format, kept (they are only used on the main thread and in the scan's
    /// own copies).
    nonisolated(unsafe) private static var formatters: [String: DateFormatter] = [:]
    nonisolated static func format(_ fmt: String) -> DateFormatter {
        if let f = formatters[fmt] { return f }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = fmt
        formatters[fmt] = f
        return f
    }

    nonisolated static func when(_ d: Date) -> String {
        let cal = Calendar.current
        let fmt = cal.isDateInToday(d) ? "'today' HH:mm" : cal.isDateInTomorrow(d) ? "'tomorrow' HH:mm"
            : abs(d.timeIntervalSinceNow) < 6 * 86400 ? "EEE HH:mm" : "d MMM HH:mm"
        return format(fmt).string(from: d)
    }

    nonisolated static func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: n >= 10_000_000 ? "%.0f M" : "%.1f M", Double(n) / 1e6)
            : n >= 1000 ? "\(n / 1000) k" : "\(n)"
    }

    static let dayKey: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    /// `--usage-demo`: fixed numbers for pictures and checks (Wednesday evening, ahead of pace).
    private func demo() {
        let now = Date()
        let reset = now.addingTimeInterval(4.6 * 86400)
        let start = reset.addingTimeInterval(-WeekPace.week)
        let pts: [(Double, Double)] = [(0.3, 4), (0.8, 14), (1.2, 21), (1.6, 33), (2.0, 41), (2.4, 52)]
        samples = pts.map { UsageSample(t: start.addingTimeInterval($0.0 * 86400).timeIntervalSince1970, w: $0.1) }
        defer { updatePace() }
        limits = PlanLimits(week: 52, weekReset: reset, session: 18, sessionReset: now.addingTimeInterval(9000), at: now.addingTimeInterval(-120), source: "Claude Code")
        let cal = Calendar.current
        var d: [String: DayTokens] = [:]
        let seq = [2.1, 3.4, 1.2, 0.3, 4.4, 2.8, 3.9, 1.7, 2.2, 4.8, 3.1, 0.6, 0.2, 2.9, 3.6, 4.1, 2.5, 3.3, 1.1, 0.4, 2.7]
        let first = cal.date(from: cal.dateComponents([.year, .month], from: now))!
        for (i, m) in seq.enumerated() {
            guard let day = cal.date(byAdding: .day, value: i, to: first), day <= now else { break }
            d[Self.dayKey.string(from: day)] = DayTokens(code: Int(m * 1_800_000), cowork: Int(m * 380_000 * (i % 3 == 0 ? 1.6 : 0.7)))
        }
        if let prev = cal.date(byAdding: .month, value: -1, to: first) {
            for i in 0..<30 { if let day = cal.date(byAdding: .day, value: i, to: prev) { d[Self.dayKey.string(from: day)] = DayTokens(code: 4_200_000, cowork: 900_000) } }
        }
        days = d
        scanned = now
    }
}

/// Reads the session files once and then only what changed (per file: size + date). Runs off the main thread.
final class TokenScan: @unchecked Sendable {
    static let shared = TokenScan()
    private let lock = NSLock()
    /// path → (size, mtime, replies: message id → (day, output tokens, cowork))
    private var cache: [String: (Int, Double, [String: (String, Int, Bool)])] = [:]
    private var loaded = false

    /// On disk between launches, so only new or grown files are read again (the first count reads ~2 months of files).
    private struct Saved: Codable { var f: [String: File] }
    private struct File: Codable { var s: Int; var m: Double; var r: [String: Reply] }
    private struct Reply: Codable { var d: String; var t: Int; var c: Bool }
    static var cacheFile: URL { PlanUsage.dir.appendingPathComponent("tokens-cache.json") }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let d = try? Data(contentsOf: Self.cacheFile), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        for (k, f) in s.f { cache[k] = (f.s, f.m, f.r.mapValues { ($0.d, $0.t, $0.c) }) }
    }
    private func save() {
        let s = Saved(f: cache.mapValues { File(s: $0.0, m: $0.1, r: $0.2.mapValues { Reply(d: $0.0, t: $0.1, c: $0.2) }) })
        try? FileManager.default.createDirectory(at: PlanUsage.dir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.cacheFile, options: .atomic) }
    }

    static var codeRoot: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects") }
    static var coworkRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/local-agent-mode-sessions")
    }

    /// Output tokens per local day, from the first day of last month.
    func run() -> [String: DayTokens] {
        lock.lock(); defer { lock.unlock() }
        load()
        var changed = false
        let cal = Calendar.current
        let thisMonth = cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
        let since = cal.date(byAdding: .month, value: -1, to: thisMonth)!
        var seen = Set<String>()
        for (root, cowork) in [(Self.codeRoot, false), (Self.coworkRoot, true)] {
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in e {
                // Cowork keeps a copy of Claude Code's own files inside each session: its audit log is the one record.
                guard url.pathExtension == "jsonl", !cowork || url.lastPathComponent == "audit.jsonl",
                      let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      v.isRegularFile == true, let m = v.contentModificationDate, m >= since else { continue }
                let size = v.fileSize ?? 0, mt = m.timeIntervalSince1970
                seen.insert(url.path)
                if let c = cache[url.path], c.0 == size, c.1 == mt { continue }
                cache[url.path] = (size, mt, Self.read(url, cowork: cowork))
                changed = true
            }
        }
        let before = cache.count
        cache = cache.filter { seen.contains($0.key) }
        if changed || cache.count != before { save() }
        // Each reply once: resumed or forked sessions repeat earlier replies in a new file.
        var replies: [String: (String, Int, Bool)] = [:]
        for (_, c) in cache { for (id, r) in c.2 { replies[id] = r } }
        let sinceKey = PlanUsage.dayKeyString(since)
        var out: [String: DayTokens] = [:]
        for (_, r) in replies where r.0 >= sinceKey {
            if r.2 { out[r.0, default: DayTokens()].cowork += r.1 } else { out[r.0, default: DayTokens()].code += r.1 }
        }
        return out
    }

    /// One file's replies: message id → (local day, output tokens). Only lines that carry usage are parsed.
    static func read(_ url: URL, cowork: Bool) -> [String: (String, Int, Bool)] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [:] }
        let needle = Array("\"output_tokens\"".utf8)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso2 = ISO8601DateFormatter()
        var out: [String: (String, Int, Bool)] = [:]
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            var start = 0
            let n = b.count
            while start < n {
                var end = start
                while end < n && b[end] != 10 { end += 1 }
                if end - start > needle.count, contains(b, start, end, needle) {
                    let line = Data(bytes: raw.baseAddress! + start, count: end - start)
                    if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                       (o["type"] as? String) == "assistant",
                       let msg = o["message"] as? [String: Any], let id = msg["id"] as? String,
                       let u = msg["usage"] as? [String: Any], let tok = (u["output_tokens"] as? NSNumber)?.intValue,
                       // Cowork writes some replies with only its own audit time.
                       let ts = (o["timestamp"] as? String) ?? (o["_audit_timestamp"] as? String),
                       let d = iso.date(from: ts) ?? iso2.date(from: ts) {
                        // A streamed reply is written more than once: the last line has its final count.
                        out[id] = (PlanUsage.dayKeyString(d), tok, cowork)
                    }
                }
                start = end + 1
            }
        }
        return out
    }

    private static func contains(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ needle: [UInt8]) -> Bool {
        let first = needle[0], m = needle.count
        var i = s
        while i + m <= e {
            if b[i] == first {
                var j = 1
                while j < m && b[i + j] == needle[j] { j += 1 }
                if j == m { return true }
            }
            i += 1
        }
        return false
    }
}

extension PlanUsage {
    nonisolated static func dayKeyString(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - Views

/// The week bar: used (colour of the verdict) and a tick where a steady week would be now.
struct PaceBar: View {
    let used: Double, expected: Double?, color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.line2)
                Capsule().fill(color).frame(width: max(2, g.size.width * min(used, 100) / 100))
                if let e = expected {
                    Rectangle().fill(Brand.ink.opacity(0.85)).frame(width: 1.5, height: g.size.height + 4)
                        .offset(x: g.size.width * min(e, 100) / 100 - 0.75)
                }
            }
        }
    }
}

/// Top bar: "WEEK ▬▬▬| 41%". Click → the panel. Hidden when this Mac has no reading at all.
struct PlanUsageChip: View {
    @ObservedObject private var u = PlanUsage.shared
    var compact = false

    var body: some View {
        Group {
            if let l = u.limits {
                let p = u.pace
                let col = p?.color ?? Brand.ink
                Button { u.panelOpen.toggle(); if u.panelOpen { u.opened() } } label: {
                    HStack(spacing: 6) {
                        if !compact { Text("WEEK").font(Brand.label(8)).tracking(0.6).foregroundStyle(Brand.mute) }
                        PaceBar(used: l.week, expected: p?.expected, color: p?.verdict == .onPace ? Brand.blue : col)
                            .frame(width: S(compact ? 30 : 44), height: S(5))
                        Text("\(Int(l.week.rounded()))%").font(.system(size: S(11.5), weight: .semibold).monospacedDigit())
                            .foregroundStyle(p?.verdict == .onPace || p?.verdict == .under ? Brand.ink : col)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(Brand.panel2))
                    .overlay(Capsule().stroke(Brand.line2))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).pointerStyle(.link)
                .help(u.chipHelp)
                .popover(isPresented: $u.panelOpen, arrowEdge: .bottom) { PlanUsagePanel().environment(\.colorScheme, .dark) }
            }
        }
    }
}

/// The panel: the week against a steady week, then the month's tokens (Claude Code vs Cowork).
struct PlanUsagePanel: View {
    @ObservedObject private var u = PlanUsage.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Claude usage").font(.system(size: S(14), weight: .semibold)).foregroundStyle(Brand.ink)
                Spacer()
                if let l = u.limits { Text("updated \(ago(l.at))").font(.system(size: S(11))).foregroundStyle(Brand.mute) }
            }
            if let l = u.limits { week(l) }
            Rectangle().fill(Brand.line).frame(height: 1)
            month
            Text(footer).font(.system(size: S(10.5))).foregroundStyle(Brand.mute.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: S(380))
        .background(Brand.panel)
    }

    @ViewBuilder private func week(_ l: PlanLimits) -> some View {
        let p = u.pace
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("WEEKLY LIMIT").font(Brand.label(8)).tracking(0.6).foregroundStyle(Brand.mute)
                Spacer()
                if let p { Text("resets \(PlanUsage.when(p.reset))").font(.system(size: S(11))).foregroundStyle(Brand.mute) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(Int(l.week.rounded()))%").font(.system(size: S(28), weight: .bold).monospacedDigit()).foregroundStyle(Brand.ink)
                if let p {
                    Text(p.label.uppercased()).font(Brand.label(8)).tracking(0.6).foregroundStyle(p.color)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(p.color.opacity(0.7)))
                    Text("steady week: \(Int(p.expected.rounded()))%").font(.system(size: S(11))).foregroundStyle(Brand.mute)
                }
            }
            if let p {
                WeekChart(pace: p, samples: u.weekSamples).frame(height: S(118))
                Text(p.sentence).font(.system(size: S(12))).foregroundStyle(p.verdict == .ahead || p.verdict == .out ? p.color : Brand.ink.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                PaceBar(used: l.week, expected: nil, color: Brand.blue).frame(height: S(6))
                Text("The reset time comes with the next Claude Code session started from Steerify.")
                    .font(.system(size: S(11))).foregroundStyle(Brand.mute).fixedSize(horizontal: false, vertical: true)
            }
            if let s = l.session, let r = l.sessionReset {
                HStack(spacing: 8) {
                    Text("5-hour session").font(.system(size: S(11.5))).foregroundStyle(Brand.ink.opacity(0.85))
                    PaceBar(used: s, expected: nil, color: s >= 90 ? Brand.red : Brand.blue).frame(height: S(5))
                    Text("\(Int(s.rounded()))% · resets \(PlanUsage.when(r))").font(.system(size: S(11)).monospacedDigit()).foregroundStyle(Brand.mute).fixedSize()
                }
            }
        }
    }

    private var month: some View {
        let cal = Calendar.current, now = Date()
        let first = cal.date(from: cal.dateComponents([.year, .month], from: now))!
        let n = cal.range(of: .day, in: .month, for: now)?.count ?? 30
        let today = cal.component(.day, from: now)
        let list: [DayTokens] = (0..<n).map { i in u.days[PlanUsage.dayKeyString(cal.date(byAdding: .day, value: i, to: first)!)] ?? DayTokens() }
        let code = list.reduce(0) { $0 + $1.code }, cowork = list.reduce(0) { $0 + $1.cowork }, total = code + cowork
        // Last month, the same number of days, for a fair comparison.
        let prevFirst = cal.date(byAdding: .month, value: -1, to: first)!
        let prev = (0..<today).reduce(0) { s, i in s + (u.days[PlanUsage.dayKeyString(cal.date(byAdding: .day, value: i, to: prevFirst)!)]?.total ?? 0) }
        let mf = PlanUsage.format("MMMM")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(mf.string(from: now).uppercased()) · OUTPUT TOKENS PER DAY").font(Brand.label(8)).tracking(0.6).foregroundStyle(Brand.mute)
                Spacer()
                if u.scanning && u.scanned == nil { ProgressView().controlSize(.mini) }
            }
            if u.scanned == nil {
                Text("Counting the tokens of your sessions…").font(.system(size: S(11.5))).foregroundStyle(Brand.mute)
            } else {
                MonthBars(days: list, today: today).frame(height: S(56))
                row("Claude Code", code, total, Brand.blue)
                row("Cowork", cowork, total, Brand.violet)
                if prev > 0 {
                    let d = Double(total - prev) / Double(prev) * 100
                    Text("vs \(mf.string(from: prevFirst)), same \(today) days: \(d >= 0 ? "+" : "")\(Int(d.rounded()))%")
                        .font(.system(size: S(11))).foregroundStyle(Brand.mute)
                }
            }
        }
    }

    private func row(_ name: String, _ n: Int, _ total: Int, _ c: Color) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 9, height: 9)
            Text(name).font(.system(size: S(12))).foregroundStyle(Brand.ink.opacity(0.9))
            Spacer()
            Text("\(PlanUsage.tokens(n))\(total > 0 ? " · \(Int((Double(n) / Double(total) * 100).rounded()))%" : "")")
                .font(.system(size: S(12)).monospacedDigit()).foregroundStyle(Brand.ink.opacity(0.9))
        }
    }

    private var footer: String {
        let src = u.limits?.source == "the Claude app" ? "the Claude app's last reading" : "Claude Code's status line"
        return "Limit from \(src); tokens counted from your Claude Code and Cowork session files. Read on this Mac only."
    }

    private func ago(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 90 ? "just now" : s < 3600 ? "\(s / 60) min ago" : s < 86400 ? "\(s / 3600) h ago" : PlanUsage.when(d)
    }
}

/// The week like Cowork's: a steady line from 0 to 100 %, the real readings, today, and where this rate leads.
struct WeekChart: View {
    let pace: WeekPace
    let samples: [UsageSample]

    var body: some View {
        Canvas { ctx, size in
            let left: CGFloat = 0, bottom = size.height - 14, top: CGFloat = 4
            let w = size.width - left, h = bottom - top
            let s0 = pace.start.timeIntervalSince1970, span = WeekPace.week
            func x(_ t: Double) -> CGFloat { left + CGFloat((t - s0) / span) * w }
            func y(_ p: Double) -> CGFloat { bottom - CGFloat(min(max(p, 0), 105) / 100) * h }
            // Days: thin lines and initials.
            let f = PlanUsage.format("EEEEE")
            for d in 0...7 {
                let xx = x(s0 + Double(d) * 86400)
                var l = Path(); l.move(to: CGPoint(x: xx, y: top)); l.addLine(to: CGPoint(x: xx, y: bottom))
                ctx.stroke(l, with: .color(Brand.line.opacity(0.9)), lineWidth: 1)
                if d < 7 {
                    let t = Text(f.string(from: Date(timeIntervalSince1970: s0 + Double(d) * 86400 + 43200))).font(.system(size: 9)).foregroundColor(Brand.mute)
                    ctx.draw(t, at: CGPoint(x: xx + w / 14, y: bottom + 8))
                }
            }
            // The limit (100 %) and the steady week.
            var lim = Path(); lim.move(to: CGPoint(x: left, y: y(100))); lim.addLine(to: CGPoint(x: left + w, y: y(100)))
            ctx.stroke(lim, with: .color(Brand.red.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var steady = Path(); steady.move(to: CGPoint(x: left, y: y(0))); steady.addLine(to: CGPoint(x: left + w, y: y(100)))
            ctx.stroke(steady, with: .color(Brand.mute.opacity(0.7)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            // The readings, up to now (the current reading last).
            let now = Date().timeIntervalSince1970
            var pts = samples.map { CGPoint(x: x($0.t), y: y($0.w)) }
            pts.append(CGPoint(x: x(min(now, s0 + span)), y: y(pace.used)))
            var area = Path(); area.move(to: CGPoint(x: pts[0].x, y: bottom)); pts.forEach { area.addLine(to: $0) }
            area.addLine(to: CGPoint(x: pts.last!.x, y: bottom)); area.closeSubpath()
            ctx.fill(area, with: .color(pace.color == Brand.ink ? Brand.blue.opacity(0.16) : pace.color.opacity(0.16)))
            var line = Path(); line.move(to: pts[0]); pts.dropFirst().forEach { line.addLine(to: $0) }
            let c = pace.verdict == .onPace || pace.verdict == .under ? Brand.blue : pace.color
            ctx.stroke(line, with: .color(c), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // Where this week's rate leads: to 100 % before the reset, or to the reset.
            if let last = pts.last, pace.verdict != .out, pace.hasRate {
                let end = pace.runsOut.map { CGPoint(x: x($0.timeIntervalSince1970), y: y(100)) } ?? CGPoint(x: left + w, y: y(pace.atReset))
                var proj = Path(); proj.move(to: last); proj.addLine(to: end)
                ctx.stroke(proj, with: .color(c.opacity(0.75)), style: StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                if pace.runsOut != nil {
                    ctx.fill(Path(ellipseIn: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6)), with: .color(Brand.amber))
                }
            }
            if let last = pts.last {
                ctx.fill(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)), with: .color(c))
                ctx.stroke(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)), with: .color(Brand.panel), lineWidth: 1.5)
            }
        }
    }
}

/// The month's days: Claude Code (blue) under Cowork (violet), today outlined, days to come empty.
struct MonthBars: View {
    let days: [DayTokens]
    let today: Int
    var body: some View {
        Canvas { ctx, size in
            let n = max(days.count, 1)
            let gap: CGFloat = 2, bw = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
            let top = CGFloat(max(days.map(\.total).max() ?? 1, 1))
            for (i, d) in days.enumerated() {
                let x0 = CGFloat(i) * (bw + gap)
                if i + 1 > today {
                    ctx.fill(Path(CGRect(x: x0, y: size.height - 2, width: bw, height: 2)), with: .color(Brand.line))
                    continue
                }
                let hc = size.height * CGFloat(d.code) / top, hw = size.height * CGFloat(d.cowork) / top
                ctx.fill(Path(roundedRect: CGRect(x: x0, y: size.height - hc, width: bw, height: max(hc, 1)), cornerRadius: 1.5), with: .color(Brand.blue))
                if hw > 0 { ctx.fill(Path(roundedRect: CGRect(x: x0, y: size.height - hc - hw, width: bw, height: hw), cornerRadius: 1.5), with: .color(Brand.violet)) }
                if i + 1 == today {
                    ctx.stroke(Path(roundedRect: CGRect(x: x0 - 1, y: 0.5, width: bw + 2, height: size.height - 1), cornerRadius: 2),
                               with: .color(Brand.ink.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
            }
        }
    }
}

// MARK: - Test hook

extension PlanUsage {
    /// `--usage-shot <file.png> [seconds]`: the panel with this Mac's real numbers (or `--usage-demo`), drawn off
    /// screen at 2× (a popover is its own window, so --snapshot does not catch it), then quit.
    static func renderShot(to path: String, after: Double) {
        PlanUsage.shared.start()
        let began = Date()
        // Waits for the first token count (or `after` seconds at most).
        func ready() -> Bool { PlanUsage.shared.scanned != nil || Date().timeIntervalSince(began) > after }
        func go() { if ready() { draw() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { go() } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { go() }
        func draw() {
            print("usage-shot: counted in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
            let view = HStack(alignment: .top, spacing: 24) {
                PlanUsageChip().fixedSize()
                PlanUsagePanel()
            }
            .padding(20).background(Brand.bg).environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: view)
            r.scale = 3
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            if let l = PlanUsage.shared.limits {
                let p = PlanUsage.shared.pace
                print("usage-shot: week \(l.week)% from \(l.source) · reset \(p.map { PlanUsage.when($0.reset) } ?? "?") · \(p?.label ?? "-") · expected \(p.map { Int($0.expected) } ?? -1)% · \(p?.sentence ?? "")")
            } else { print("usage-shot: no limit reading") }
            let d = PlanUsage.shared.days
            print("usage-shot: \(d.count) days with tokens · code \(d.values.reduce(0) { $0 + $1.code }) · cowork \(d.values.reduce(0) { $0 + $1.cowork })")
            NSApp.terminate(nil)
        }
    }
}
