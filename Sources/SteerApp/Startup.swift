import AppKit

// MARK: - Startup: what the app is doing while it is not ready (choice startup-ux, option B, request r261204-185712)
//
// Four real phases, each with a live count, on the switch-loader card (SwitchLoader.swift → showStartup):
//   1. Checking sessions        last time's sessions read back (and which ones stopped mid-work)
//   2. Warming them up          each Claude session's SessionStart hook came in (not "warming up" anymore)
//   3. Categorising and summarising   session summaries, "Since you left" lines, the restart check (Apple Intelligence)
//   4. Re-organising the project status   boards built, where you left off, next steps, nudges (with the final states)
// "Since you left" and "Back from a restart" wait for `ready`, so they open complete. After `cap` seconds the app
// opens anyway; a phase that is not done says "later" and its part fills in as before.

@MainActor
final class Startup: ObservableObject {
    static let shared = Startup()

    enum Phase: Int, CaseIterable {
        case check, warm, sort, status
        var title: String {
            switch self {
            case .check: return "Checking sessions"
            case .warm: return "Warming them up"
            case .sort: return "Categorising and summarising"
            case .status: return "Re-organising the project status"
            }
        }
    }
    enum State { case wait, now, done, late }
    struct Row: Equatable { var state: State = .wait; var count = "" }

    @Published private(set) var rows = Array(repeating: Row(), count: Phase.allCases.count)
    @Published private(set) var ready = false
    /// The cap was hit: what was not done fills in later (the old, progressive way).
    private(set) var timedOut = false
    private var waiters: [() -> Void] = []
    private var begun = false
    private var began = Date()
    private var warmTimer: Timer?
    private var warmDone = false, sortDone = false

    /// Longest the card stays: then the app opens with what is ready.
    static let cap: TimeInterval = 10
    /// Shortest: a fast start still reads as four ticks, not a flicker. `--startup-min <s>` holds it (screenshots).
    static var minimum: TimeInterval = {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--startup-min").flatMap { $0 + 1 < a.count ? Double(a[$0 + 1]) : nil } ?? 0.9
    }()
    /// Test runs and `--no-startup` skip it: ready at once.
    static var enabled: Bool {
        let a = CommandLine.arguments
        return !a.contains("--no-startup") && (!a.contains("--background") || a.contains("--test-persist") || a.contains("--startup"))
    }
    /// `--since-hours <h>`: the "Since you left" brief as if you were away that long.
    static var forcedSince: Date? {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--since-hours").flatMap { $0 + 1 < a.count ? Double(a[$0 + 1]) : nil }
            .map { Date().addingTimeInterval(-$0 * 3600) }
    }

    /// Run `f` once the app is ready (now, if it already is).
    func whenReady(_ f: @escaping () -> Void) { if ready { f() } else { waiters.append(f) } }

    /// At launch, from the window's onAppear: shows the card, restores the sessions, runs the phases.
    func begin(_ model: AppModel) {
        guard !begun else { return }
        begun = true
        guard Self.enabled else { model.restoreSessions(); finish(); return }
        began = Date()
        set(.check, .now, "")
        SwitchLoader.shared.showStartup(model.project?.name ?? ProjectStore.appName, rows: rows)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cap) { [weak self] in self?.finish(timedOut: true) }
        // One turn so the card is committed before the restore takes the main thread.
        DispatchQueue.main.async { [weak self] in self?.check(model) }
    }

    // MARK: Phases

    private func claudeSessions(_ model: AppModel) -> [TerminalSession] { model.sessions.filter { $0.kind == .claude } }

    private func check(_ model: AppModel) {
        model.restoreSessions()
        let n = claudeSessions(model).count, shells = model.sessions.count - n
        let stopped = ResumeInterrupted.shared.found.count
        var parts = [n == 0 ? "none open" : "\(n) found"]
        if shells > 0 { parts.append("\(shells) shell\(shells == 1 ? "" : "s")") }
        if stopped > 0 { parts.append("\(stopped) stopped mid-work") }
        set(.check, .done, parts.joined(separator: " · "))
        warm(model)
        sort(model)
    }

    private func warm(_ model: AppModel) {
        let total = claudeSessions(model).count
        guard total > 0 else { set(.warm, .done, "nothing to warm"); warmDone = true; status(model); return }
        set(.warm, .now, "0 / \(total)")
        // Only while starting: hook events land in files the StatusWatcher reads; this just reads the states.
        warmTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, !self.ready else { t.invalidate(); return }
                let list = self.claudeSessions(model)
                let warm = list.filter { $0.status != .starting || $0.stuck != nil || !$0.running }.count
                self.set(.warm, warm >= list.count ? .done : .now, "\(warm) / \(list.count) ready")
                if warm >= list.count { t.invalidate(); self.warmDone = true; self.status(model) }
            }
        }
    }

    private func sort(_ model: AppModel) {
        let ids = claudeSessions(model).compactMap(\.claudeId)
        var brief = SinceYouLeft.draft(model, force: Self.forcedSince)
        let since = brief?.chapters.indices.filter { SinceYouLeft.needsSummary(brief!.chapters[$0]) } ?? []
        let restart = ResumeInterrupted.shared.classifying
        let total = ids.count + since.count + (restart == nil ? 0 : 1)
        let ai = LocalAI.ready ? " · Apple Intelligence" : ""
        guard total > 0 else { SinceYouLeft.prepared = brief; set(.sort, .done, "nothing new"); sortDone = true; status(model); return }
        set(.sort, .now, "0 / \(total)" + ai)
        Task { @MainActor in
            var n = 0
            let tick: @MainActor () -> Void = { [weak self] in
                n += 1
                if let self, !self.ready { self.set(.sort, .now, "\(n) / \(total)" + ai) }
            }
            for s in claudeSessions(model) { _ = model.outlook(s) }                  // needs you / next step / done
            for id in ids { _ = await SessionSummaries.summary(id); tick() }         // the cards' two lines
            for i in since {                                                         // the brief's lines, opened as is
                if let line = await SinceYouLeft.summarise(brief!.chapters[i]) { brief!.chapters[i].line1 = line; brief!.chapters[i].ai = true }
                tick()
            }
            SinceYouLeft.prepared = brief
            if let restart { await restart.value; tick() }                           // mid-work, finished or waiting
            guard !ready else { return }
            set(.sort, .done, "\(total) / \(total)" + ai)
            sortDone = true
            status(model)
        }
    }

    /// Last: with the final session states and summaries in, the boards and "where you left off" are built once.
    private func status(_ model: AppModel) {
        guard warmDone, sortDone, !ready else { return }
        set(.status, .now, "")
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.ready else { return }
            var items = 0, waiting = 0
            for p in model.projects { _ = model.board(for: p) }          // every project's board watched and built
            if let p = model.project {
                items = model.board(for: p).roadmap.filter { $0.status != "done" }.count
                _ = model.whereYouLeftOff(p)
                _ = model.nextSteps(p)
                model.evaluateNudges()
                waiting = model.groupedNudges(p.id).count
            }
            var line = "\(items) key results"
            if waiting > 0 { line += " · \(waiting) for you" }
            self.set(.status, .done, line)
            self.finish()
        }
    }

    // MARK: Ready

    private func finish(timedOut: Bool = false) {
        guard !ready else { return }
        let left = Self.minimum - Date().timeIntervalSince(began)
        if !timedOut, left > 0, Self.enabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in self?.finish() }
            return
        }
        if timedOut {
            self.timedOut = true
            for p in Phase.allCases where rows[p.rawValue].state != .done { set(p, .late, rows[p.rawValue].count.isEmpty ? "later" : rows[p.rawValue].count + " · later") }
            NSLog("startup: cap hit after \(Int(Self.cap)) s: " + rows.map { "\($0.state)" }.joined(separator: ","))
        }
        warmTimer?.invalidate(); warmTimer = nil
        ready = true
        NSLog("startup: ready in \(String(format: "%.2f", Date().timeIntervalSince(began))) s")
        let fade = Self.enabled ? SwitchLoader.shared.finishStartup() : 0
        let run = waiters; waiters = []
        // The card grows away first; then "Since you left" / "Back from a restart" open in its place.
        DispatchQueue.main.asyncAfter(deadline: .now() + fade) { run.forEach { $0() } }
    }

    private func set(_ p: Phase, _ s: State, _ count: String) {
        var r = rows
        r[p.rawValue] = Row(state: s, count: count)
        guard r != rows else { return }
        rows = r
        SwitchLoader.shared.updateStartup(rows)
    }
}
