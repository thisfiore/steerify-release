import AppKit
import Foundation

// MARK: - Session flow (request r261119-094953)
//
// 1. Active sessions first: the tabs are ordered needs you → rowing → warming up → idle → wrapped / ended.
// 2. Wrapped sessions: the work is through its cycle (released, done, ended) → dimmed, "done", one click closes them all.
//    Closing never loses anything: the Claude conversation stays resumable from the item.
// 3. One feature, one conversation: design (choice) → dev (road) → test → release share the same Claude session,
//    so the context is not rebuilt at every step. The thread of an item is the roadmap key result it belongs to.

extension BoardStore {
    /// The road refs ("road:<slug>") an item belongs to.
    func roads(of ref: String) -> Set<String> { memoized("roads:" + ref) { computeRoads(of: ref) } }
    private func computeRoads(of ref: String) -> Set<String> {
        let parts = ref.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        let (kind, id) = (parts[0], parts[1])
        func roadRef(_ textOrSlug: String) -> String? {
            let s = BoardFiles.slug(textOrSlug)
            return roadmap.first { $0.id == s || $0.id == textOrSlug || $0.text == textOrSlug }.map { "road:" + $0.id }
        }
        switch kind {
        case "road": return [ref]
        case "test": return Set(ships.first { $0.id == id }?.roads.compactMap(roadRef) ?? [])
        case "choice": return Set(ships.filter { $0.choices.contains(id) }.flatMap { $0.roads.compactMap(roadRef) })
        case "request":
            let became = RequestLog.cached(project.boardDir).first { $0.id == id }?.became ?? []
            var out = Set(became.filter { $0.hasPrefix("road:") })
            for b in became where !b.hasPrefix("road:") && !b.hasPrefix("track:") { out.formUnion(roads(of: b)) }
            if let r = roadmap.first(where: { $0.request == id }) { out.insert("road:" + r.id) }
            return out
        default: return []
        }
    }

    /// Every board item of the same feature as `ref`: its key result(s), the deliveries for them, the choices they built,
    /// the requests that became them. Includes `ref` itself.
    /// A request's thread reads the request log (outside the board): it expires; every other thread lasts until the board changes.
    func thread(of ref: String) -> Set<String> { memoized("thread:" + ref, durable: !ref.hasPrefix("request:")) { computeThread(of: ref) } }
    /// Delivery road text → "road:<id>", built once per board (it was a scan of the whole roadmap per delivery per row).
    private func roadRefIndex(_ text: String) -> String? {
        let ix: [String: String] = memoized("roadRefIndex", durable: true) {
            var m: [String: String] = [:]
            for r in roadmap.reversed() { m[r.text] = "road:" + r.id }   // first match wins, as before
            for r in roadmap.reversed() { m["#slug:" + r.id] = "road:" + r.id }
            return m
        }
        return ix["#slug:" + BoardFiles.slug(text)] ?? ix[text]
    }
    private func computeThread(of ref: String) -> Set<String> {
        let roads = roads(of: ref)
        var out: Set<String> = [ref]
        // Same origin (the request or item that asked them) → same piece of work: the origin and all its choices.
        let origin = ref.hasPrefix("choice:") ? decisions.first { "choice:" + $0.id == ref }?.origin : ref
        if let origin {
            let siblings = decisions.filter { $0.origin == origin }.map { "choice:" + $0.id }
            if !siblings.isEmpty { out.insert(origin); out.formUnion(siblings) }
        }
        guard !roads.isEmpty else { return out }
        out.formUnion(roads)
        for s in ships where !roads.isDisjoint(with: Set(s.roads.compactMap(roadRefIndex))) {
            out.insert("test:" + s.id)
            out.formUnion(s.choices.map { "choice:" + $0 })
        }
        for r in roadmap where roads.contains("road:" + r.id) { if let q = r.request { out.insert("request:" + q) } }
        return out
    }

    /// Is this item through its cycle? Released (live), done, request closed, choice built and its delivery live.
    func isFinished(_ ref: String) -> Bool {
        let parts = ref.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return false }
        let id = parts[1]
        switch parts[0] {
        case "test": return ships.first { $0.id == id }?.status == "live"
        case "road": return roadmap.first { $0.id == id }?.status == "done"
        case "choice":
            guard let d = decisions.first(where: { $0.id == id }), isBuilt(d) else { return false }
            let built = ships.filter { $0.choices.contains(id) }
            return !built.isEmpty && built.allSatisfy { $0.status == "live" }
        case "request":
            guard let r = RequestLog.cached(project.boardDir).first(where: { $0.id == id }) else { return false }
            if ["done", "discarded"].contains(r.status) { return true }
            let roads = r.became.filter { $0.hasPrefix("road:") }
            return !roads.isEmpty && roads.allSatisfy(isFinished)
        case "track":
            let items = roadmap.filter { BoardFiles.slug($0.track) == id }
            return !items.isEmpty && items.allSatisfy { $0.status == "done" }
        default: return false
        }
    }

    /// Latest Claude conversation started for any item of the thread (newest first).
    func lastLink(inThread refs: Set<String>) -> SessionLink? {
        links.filter { refs.contains($0.item) }.max { $0.started < $1.started }
    }
}

extension AppModel {
    /// Finished: the process ended, Claude is idle and every item it covers is through its cycle, or (SessionOutlook.swift)
    /// it is idle with nothing open outside the board: no question, no next step, or a newer session took its work.
    func isWrapped(_ s: TerminalSession) -> Bool {
        // Asked for every session by the tab bar, the session list, the menu bar and their sort orders, in one draw.
        TurnMemo.get("wrapped:\(s.id)") { computeWrapped(s) }
    }
    private func computeWrapped(_ s: TerminalSession) -> Bool {
        if !s.running { return true }
        if yourTurn(s) != nil { return false }      // waits on you on the board: not done
        if handedOff(s) { return false }            // a release is shipping it: not done until it is live
        if case .shells? = outlook(s) { return false }   // background shells still run: Claude goes on after them
        if outlook(s)?.isDone == true { return true }
        guard s.kind == .claude, s.status == .idle,
              let p = projects.first(where: { $0.id == s.projectId }), let item = s.item else { return false }
        let b = board(for: p)
        let refs = [item.ref] + s.alsoRefs
        return refs.allSatisfy(b.isFinished)
    }

    /// Tabs in the order that matters: needs you, rowing, warming up, idle, shells, wrapped. Stable inside a group.
    func orderedSessions(of projectId: String) -> [TerminalSession] {
        func rank(_ s: TerminalSession) -> Int {
            if isWrapped(s) { return 9 }
            if s.kind != .claude { return 5 }
            switch s.status { case .waiting: return 0; case .working: return 1; case .starting: return 2; case .idle: return 3; case .ended: return 9 }
        }
        // Each session is ranked once (not on every comparison of the sort), and the order once per draw.
        return TurnMemo.get("ordered:" + projectId) {
            // Pinned sessions first (in the order they were opened), then by who moves.
            sessions(of: projectId).enumerated().map { (($0.element.pinned && $0.element.running ? 0 : 1), rank($0.element), $0.offset, $0.element) }
                .sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.map(\.3)
        }
    }

    /// The sessions "Close N done" closes: wrapped ones, never a pinned one (request r261124-081408): a pin means keep it.
    func wrappedSessions(of projectId: String) -> [TerminalSession] { sessions(of: projectId).filter { !$0.pinned && isWrapped($0) } }

    /// "Close N done": the conversations stay resumable from their items. Pinned sessions stay open.
    func closeWrapped(projectId: String) {
        for s in wrappedSessions(of: projectId) { close(s) }
    }

    /// A live session already working on the same feature (thread), other than the item itself.
    func liveThreadSession(projectId: String, ref: String) -> TerminalSession? {
        guard let p = projects.first(where: { $0.id == projectId }) else { return nil }
        let refs = board(for: p).thread(of: ref)
        guard refs.count > 1 else { return nil }
        return sessions.first { $0.projectId == projectId && $0.kind == .claude && $0.running && refs.contains(where: $0.covers) }
    }
}

// MARK: - Test hook: `--flow-demo ref1,ref2,…[;status,…]` (background instances only)
// Prints each ref's thread + finished state, dry-starts them in order (same feature → same session),
// then sets the given hook statuses on the resulting sessions so the tab order and "done" state can be seen.
enum SessionFlowDemo {
    static func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
    @MainActor static func run(_ m: AppModel, _ arg: String) {
        guard CommandLine.arguments.contains("--background"), let p = m.project else { return }
        let parts = arg.split(separator: ";").map(String.init)
        let refs = parts[0].split(separator: ",").map(String.init)
        let statuses = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : []
        let b = m.board(for: p)
        for r in refs {
            log("[flow] \(r) finished=\(b.isFinished(r)) thread=\(b.thread(of: r).sorted())")
        }
        for r in refs {
            guard let ref = ItemRef(ref: r) else { continue }
            let before = m.sessions.count
            let s = m.start(projectId: p.id, item: ref, intent: m.naturalIntent(BoardFiles.resolve(ref, in: p), in: p), dry: true)
            log("[flow] start \(r) → \(m.sessions.count > before ? "new session" : "continued in \(s?.title ?? "-")")")
        }
        for (s, st) in zip(m.sessions(of: p.id), statuses) {
            if st == "ended" { s.running = false; s.status = .ended } else if let v = SessionStatus(rawValue: st) { s.status = v; s.statusAt = Date().addingTimeInterval(-600) }
        }
        m.sessionsChanged()
        log("[flow] order: " + m.orderedSessions(of: p.id).map { "\($0.title)\(m.isWrapped($0) ? " (done)" : "")" }.joined(separator: " | "))
    }
}

/// Test hook `--flow-script "<seconds>:<n>=<status>[:<tool>|<detail>];…"` (with `--flow-demo`): the demo sessions change
/// over time, for the landing clips. `n` = the n-th session of the project (0-based, as started); the optional tool and
/// detail become that card's last action, as a PreToolUse hook would write it ("Edit|app.js", "Bash|npm test").
enum SessionFlowScript {
    @MainActor static func run(_ m: AppModel, _ spec: String) {
        guard CommandLine.arguments.contains("--background") else { return }
        for step in spec.split(separator: ";") {
            let p = step.split(separator: ":", maxSplits: 2).map(String.init)
            guard p.count >= 2, let at = Double(p[0]) else { continue }
            let kv = p[1].split(separator: "=").map(String.init)
            guard kv.count == 2, let n = Int(kv[0]) else { continue }
            let act = p.count > 2 ? p[2].split(separator: "|", maxSplits: 1).map(String.init) : []
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                guard let proj = m.project else { return }
                let all = m.sessions(of: proj.id)
                guard n < all.count else { return }
                let s = all[n]
                if kv[1] == "ended" { s.running = false; s.status = .ended } else if let v = SessionStatus(rawValue: kv[1]) { s.status = v; s.statusAt = Date() }
                if let tool = act.first {
                    try? FileManager.default.createDirectory(at: SessionHooks.dir, withIntermediateDirectories: true)
                    let line = "\(tool)\t\(Date().timeIntervalSince1970)\t\(act.count > 1 ? act[1] : "")\n"
                    try? line.write(to: SessionHooks.dir.appendingPathComponent(s.id.uuidString + ".act"), atomically: true, encoding: .utf8)
                }
                m.sessionsChanged()
            }
        }
    }
}

/// Test hook `--background --origin-ping-demo` (scratch project selected): a dry session started from the first
/// request that asked choices; answer them one by one and log whether that session is pinged (only after the last).
enum OriginPingDemo {
    static func log(_ s: String) { FileHandle.standardError.write(("[origin] " + s + "\n").data(using: .utf8)!) }
    @MainActor static func run(_ m: AppModel) {
        guard CommandLine.arguments.contains("--background"), let p = m.project else { return }
        let b = m.board(for: p)
        guard let origin = b.decisions.compactMap(\.origin).first, let ref = ItemRef(ref: origin) else { log("no choice with an origin"); return }
        let kids = b.decisions.filter { $0.origin == origin }
        guard let s = m.start(projectId: p.id, item: ref, intent: .build, dry: true) else { log("no session"); return }
        // `--origin-ping-busy`: the asking session is working, so answers must wait in READY as queued, never vanish.
        let busy = CommandLine.arguments.contains("--origin-ping-busy")
        s.status = busy ? .working : .idle
        m.evaluateNudges()   // sets the baseline before any answer
        log("session \(s.title) covers \(origin); choices: \(kids.map(\.id))")
        var step = 0
        func next() {
            guard step < kids.count else {
                log("handled: \(kids.map { m.liveSession(for: "choice:" + $0.id, in: p) === s })")
                log("session also covers: \(s.alsoRefs)")
                if busy && !CommandLine.arguments.contains("--origin-ping-hold") {   // the session stops: the queued answers go to it, in one line
                    s.status = .idle; m.rushNudges.insert(p.id); m.evaluateNudges()
                    log("session idle → pinged: \(m.recentPings.map(\.ref)) · ready: \(m.nudges.map(\.ref))")
                }
                if !CommandLine.arguments.contains("--origin-ping-hold") { NSApp.terminate(nil) }
                return
            }
            let d = kids[step]; step += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {   // answers are ISO-stamped to the ms; keep them apart
                let before = m.recentPings.count
                m.board(for: p).setChoice(d, pick: d.options.first?.id, note: "demo")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    m.evaluateNudges()
                    log("answered \(d.id) → pinged: \(m.recentPings.count > before ? m.recentPings.prefix(m.recentPings.count - before).map(\.ref).joined(separator: ", ") : "no") · open siblings: \(m.openSiblings(of: "choice:" + d.id, in: p)) · ready: \(m.nudges.map { "\($0.ref) [\($0.queuedNote ?? "\($0.kind)")]" })")
                    next()
                }
            }
        }
        next()
    }
}
