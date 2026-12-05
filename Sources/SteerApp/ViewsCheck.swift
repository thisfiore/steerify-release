import AppKit

// MARK: - Views check (every release, scripts/views-check.sh): open each main view and use it like a person
//
// The speed check scrolls in even 60 pt steps; on 2 Dec Choices froze for good under a real trackpad and it never saw it.
// Here each view is opened and used: uneven scrolling with momentum and reversals, the board changing meanwhile (sessions
// write it all the time), search, filters, jumps, opening items, another window size. A watchdog off the main thread
// catches a stuck app: it says in which step, samples the process and exits 3. Test copies only (`--background`).

@MainActor
enum ViewsCheck {
    /// Shared with the watchdog thread.
    final class Beat: @unchecked Sendable {
        private let lock = NSLock()
        private var at = ProcessInfo.processInfo.systemUptime, name = "open", worst = 0.0, worstIn = "open"
        func tick(_ step: String? = nil) {
            lock.lock(); defer { lock.unlock() }
            let gap = ProcessInfo.processInfo.systemUptime - at      // stops while the Mac sleeps: a closed lid is not a freeze
            if gap > worst { worst = gap; worstIn = name }
            at = ProcessInfo.processInfo.systemUptime; if let step { name = step }
        }
        var state: (gap: Double, step: String, worst: Double, worstIn: String) {
            lock.lock(); defer { lock.unlock() }
            return (ProcessInfo.processInfo.systemUptime - at, name, worst, worstIn)
        }
    }

    /// Seconds without an answer from the main thread = stuck.
    nonisolated static let stuckAfter = 6.0

    static func run(_ w: NSWindow, _ m: AppModel, view: String, out: String) {
        guard let p = m.project else { finish(out, ["ok": false, "error": "no project"]); return }
        let beat = Beat()
        let b = m.board(for: p)
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 0.25)
                let s = beat.state
                guard s.gap > stuckAfter else { continue }
                let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                t.arguments = ["\(getpid())", "2", "-file", out + ".sample.txt"]
                t.standardOutput = FileHandle.nullDevice; t.standardError = FileHandle.nullDevice
                try? t.run(); t.waitUntilExit()
                let r: [String: Any] = ["ok": false, "view": view, "stuckIn": s.step, "sample": out + ".sample.txt"]
                try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]).write(to: URL(fileURLWithPath: out))
                _exit(3)
            }
        }
        var seed: UInt64 = CommandLine.arguments.firstIndex(of: "--seed").flatMap { i in i + 1 < CommandLine.arguments.count ? UInt64(CommandLine.arguments[i + 1]) : nil } ?? 7
        func rnd(_ a: Double, _ z: Double) -> Double {      // same numbers for the same seed: a failure can be run again
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return a + (z - a) * Double(seed >> 33) / Double(1 << 31)
        }
        var done: [String] = []
        /// Waits in short slices, so the longest wait is the app's, not ours.
        func pause(_ s: Double) async {
            for _ in 0..<max(1, Int(s / 0.05)) { try? await Task.sleep(for: .milliseconds(50)); beat.tick() }
        }
        func step(_ name: String, _ act: () async -> Void) async {
            beat.tick(name); await act(); await pause(0.25); done.append(name)
        }
        /// Flicks: a burst in one direction that slows down, then another, up or down; the board reloads now and then.
        func scroll(_ flicks: Int) async {
            for f in 0..<flicks {
                guard let s = PerfBench.boardScroll(w), let doc = s.documentView else { return }
                let clip = s.contentView
                var v = rnd(40, 900) * (rnd(0, 1) < 0.62 ? 1 : -1)
                while abs(v) > 1.5 {
                    let maxY = max(0, doc.frame.height - clip.bounds.height)
                    let y = min(maxY, max(0, (doc.isFlipped ? clip.bounds.minY : maxY - clip.bounds.minY) + v))
                    clip.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? y : maxY - y))
                    s.reflectScrolledClipView(clip)
                    v *= 0.72
                    try? await Task.sleep(for: .milliseconds(8)); beat.tick()
                }
                if f % 5 == 2 { b.reload() }
                if f % 7 == 6 { m.objectWillChange.send() }
            }
        }
        /// A slow drag with real wheel events, a point or two at a time: a card that measures one height and is placed at
        /// another loops only when its edge sits exactly at the window's border, so every offset is crossed, down and up.
        func drag(_ most: Int) async {
            for dir in [-1.0, 1.0] {
                var still = 0, last = CGFloat.infinity
                for _ in 0..<most {
                    guard let s = PerfBench.boardScroll(w),
                          let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(dir * rnd(1, 4)), wheel2: 0, wheel3: 0),
                          let ev = NSEvent(cgEvent: e) else { return }
                    s.scrollWheel(with: ev)
                    w.contentView?.layoutSubtreeIfNeeded()
                    if rnd(0, 1) < 0.3 { m.objectWillChange.send() }      // sessions at work change the app's state all the time
                    if rnd(0, 1) < 0.01 { b.reload() }
                    try? await Task.sleep(for: .milliseconds(2)); beat.tick()
                    still = s.contentView.bounds.minY == last ? still + 1 : 0
                    last = s.contentView.bounds.minY
                    if still > 40 { break }
                }
            }
        }
        func resize(_ dw: CGFloat) { var f = w.frame; f.size.width += dw; w.setFrame(f, display: true) }
        let refs: [String] = ["test": b.ships.map { "test:" + $0.id }, "choice": b.decisions.map { "choice:" + $0.id },
                              "road": b.roadmap.map { "road:" + $0.id }][view] ?? []

        Task { @MainActor in
            await pause(0.5)
            switch view {
            case "ready", "task", "release":
                await step("scroll") { await scroll(20) }
                await step("board changes") { for _ in 0..<5 { b.reload(); await pause(0.1) } }
                await step("narrower window") { resize(-260) }
                await step("scroll again") { await scroll(15) }
                await step("wider window") { resize(260) }
            case "test", "choice", "road":
                await step("scroll open") { await scroll(40) }
                await step("slow drag") { await drag(2200) }
                await step("every state") { m.showFiltered(projectId: p.id, tab: view, query: ""); await pause(0.8) }
                await step("scroll all") { await scroll(60) }
                await step("search") { for q in ["a", "ap", "app", "zzzz", ""] { m.pageQuery[p.id + "|" + view] = q; await pause(0.3) } }
                for (i, r) in [refs.first, refs.last, refs.isEmpty ? nil : refs[refs.count / 2]].compactMap({ $0 }).enumerated() {
                    await step("jump \(i + 1)") { m.focusItem(projectId: p.id, ref: r); await pause(1.2) }
                    await step("scroll after jump \(i + 1)") { await scroll(12) }
                }
                await step("narrower window") { resize(-300) }
                await step("scroll narrow") { await scroll(30) }
                await step("wider window") { resize(300) }
                if view == "test" {
                    await step("grid") { Prefs.store.set("grid", forKey: Prefs.testLayout); await pause(0.5); await scroll(20) }
                    await step("list") { Prefs.store.set("list", forKey: Prefs.testLayout); await pause(0.5); await scroll(20) }
                    if let s = b.ships.first(where: { !$0.shots.isEmpty }) {
                        await step("open a picture") {
                            m.preview = PreviewState(projectId: p.id, ref: "test:" + s.id, title: s.title, dir: p.boardDir, images: s.shots.map(\.img), index: 0, version: s.version)
                            await pause(1); m.preview = nil
                        }
                    }
                }
                await step("switch tab and back") {
                    for t in ["ready", view, "release", view, "task", view] { Prefs.store.set(t, forKey: Prefs.boardTab); await pause(0.35) }
                }
                await step("scroll after switching") { await scroll(25) }
            case "search":
                for q in ["", "a", "roadmap", "choice", "zzzz"] {
                    await step("search “\(q)”") { m.paletteSeed = q; m.paletteOpen = true; await pause(0.6); m.paletteOpen = false }
                }
            case "request":
                let long = String(repeating: "Thread 0 crashed: 0x1c6129060 NSHostingView.layout() + 480\n", count: 160_000)   // ~9 MB
                await step("open, type") { m.requestSeed = "The export button does nothing"; m.requestOpen = true; await pause(1) }
                await step("very long text") { m.requestOpen = false; await pause(0.3); m.requestSeed = long; m.requestOpen = true; await pause(2) }
                await step("close") { m.requestOpen = false }
                await step("all requests") { m.requestsListOpen = true; await pause(1); await scroll(15); m.requestsListOpen = false }
            default:
                finish(out, ["ok": false, "error": "unknown view \(view)"]); return
            }
            let s = beat.state
            finish(out, ["ok": true, "view": view, "steps": done, "worstStallMs": Int(s.worst * 1000), "worstIn": s.worstIn])
        }
    }

    private static func finish(_ out: String, _ r: [String: Any]) {
        try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]).write(to: URL(fileURLWithPath: out))
        exit((r["ok"] as? Bool) == true ? 0 : 3)
    }
}
