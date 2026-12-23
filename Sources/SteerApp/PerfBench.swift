import AppKit

/// Test hooks for speed: scroll the board and time every frame, click a point like a person. Test windows only.
@MainActor
enum PerfBench {
    /// The board's list: the tallest scroll view in the window.
    static func boardScroll(_ w: NSWindow) -> NSScrollView? {
        var best: NSScrollView? = nil
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, let d = s.documentView,
               d.frame.height > (best?.documentView?.frame.height ?? 0), s.frame.width > 400 { best = s }
            v.subviews.forEach(walk)
        }
        if let root = w.contentView?.superview ?? w.contentView { walk(root) }
        return best
    }

    static func scroll(_ w: NSWindow, out: String) {
        guard let s = boardScroll(w), let doc = s.documentView else { NSLog("scroll-bench: no scroll view"); NSApp.terminate(nil); return }
        let clip = s.contentView
        var times: [Double] = []
        var y: CGFloat = 0, down = true, laps = 0
        func step() {
            let maxY = max(0, doc.frame.height - clip.bounds.height)
            y = down ? min(maxY, y + 60) : max(0, y - 60)
            let t0 = CFAbsoluteTimeGetCurrent()
            clip.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? y : maxY - y))
            s.reflectScrolledClipView(clip)
            w.contentView?.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            if down && y >= maxY { down = false; laps += 1 }
            else if !down && y <= 0 { laps += 1 }
            if laps >= 2 || times.count > 2000 { finish(); return }
            DispatchQueue.main.async { step() }
        }
        func finish() {
            let sorted = times.sorted()
            let avg = times.reduce(0, +) / Double(max(times.count, 1))
            let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
            let r: [String: Any] = ["frames": times.count, "avgMs": (avg * 10).rounded() / 10, "p95Ms": (p95 * 10).rounded() / 10,
                                    "maxMs": ((sorted.last ?? 0) * 10).rounded() / 10, "height": Int(doc.frame.height)]
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) { try? d.write(to: URL(fileURLWithPath: out)) }
            NSLog("scroll-bench: \(r)")
            NSApp.terminate(nil)
        }
        step()
    }

    static func switchProjects(_ w: NSWindow, _ m: AppModel, to other: String, out: String) {
        guard let home = m.selectedProjectId, m.projects.contains(where: { $0.id == other }) else {
            NSLog("switch-bench: no project \(other)"); NSApp.terminate(nil); return
        }
        var times: [Double] = []
        var targets = Array(repeating: [other, home], count: 4).flatMap { $0 }
        func step() {
            guard !targets.isEmpty else { finish(); return }
            let id = targets.removeFirst()
            let t0 = CFAbsoluteTimeGetCurrent()
            m.selectedProjectId = id
            w.contentView?.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            // Let async work settle between switches, as between two real clicks.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { step() }
        }
        func finish() {
            let warm = Array(times.dropFirst(2)).sorted()
            let r: [String: Any] = ["coldMs": ((times.first ?? 0) * 10).rounded() / 10,
                                    "warmAvgMs": ((warm.reduce(0, +) / Double(max(warm.count, 1))) * 10).rounded() / 10,
                                    "maxMs": ((times.max() ?? 0) * 10).rounded() / 10, "switches": times.count]
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) { try? d.write(to: URL(fileURLWithPath: out)) }
            NSLog("switch-bench: \(r)")
            NSApp.terminate(nil)
        }
        step()
    }

    /// `--topbar-check <out.json>`: are the top bar items where they belong after a project switch or a resize, before any
    /// mouse move? Each item is read as it is, then the toolbar is laid out from scratch and read again: a difference is
    /// the shift you would see until you hover (request r261223-162518).
    static func topBar(_ w: NSWindow, _ m: AppModel, out: String) {
        func all(_ v: NSView, _ kind: String) -> [NSView] {
            (String(describing: type(of: v)).contains(kind) ? [v] : []) + v.subviews.flatMap { all($0, kind) }
        }
        guard let bar = w.standardWindowButton(.closeButton)?.superview?.superview else { NSApp.terminate(nil); return }
        /// Per item: its view in the bar, and what it draws inside it.
        func read() -> [String: [Double]] {
            var r: [String: [Double]] = [:]
            for (i, h) in all(bar, "ToolbarItemHostingView").enumerated() {
                let f = h.convert(h.bounds, to: bar)
                let drawn = h.subviews.filter { !$0.isHidden }.map(\.frame).reduce(NSRect.null) { $0.union($1) }
                let want = h.fittingSize
                r["item\(i)"] = [f.minX, f.midY, f.width, f.height, drawn.minX, drawn.midY - h.bounds.midY, drawn.width, want.width, want.height].map { (Double($0) * 10).rounded() / 10 }
            }
            return r
        }
        var rows: [[String: Any]] = [], bad = 0
        let ids = m.projects.map(\.id), widths: [CGFloat] = [1500, 1180, 1000, 1320, 1728]
        var steps: [(String, () -> Void)] = []
        for k in 0..<3 { for id in ids {
            steps.append(("project \(id)", { m.selectedProjectId = id }))
            let wd = widths[(k * ids.count + steps.count) % widths.count]
            steps.append(("width \(Int(wd))", { w.setContentSize(NSSize(width: wd, height: 700)) }))
            // Both in one go: the density changes while the toolbar is still placing the other project's items.
            let next = ids[(ids.firstIndex(of: id)! + 1) % ids.count], wd2 = widths[(steps.count + 2) % widths.count]
            steps.append(("both \(next) \(Int(wd2))", { m.selectedProjectId = next; w.setContentSize(NSSize(width: wd2, height: 700)) }))
        } }
        func step() {
            guard !steps.isEmpty else {
                let r: [String: Any] = ["steps": rows.count, "shifted": bad, "rows": rows]
                if let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys, .prettyPrinted]) { try? d.write(to: URL(fileURLWithPath: out)) }
                NSApp.terminate(nil); return
            }
            let (name, act) = steps.removeFirst()
            act()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                let seen = read()
                for v in all(bar, "NSToolbar") + all(bar, "ToolbarItemHostingView") { v.invalidateIntrinsicContentSize(); v.needsUpdateConstraints = true; v.needsLayout = true }
                bar.layoutSubtreeIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let settled = read()
                    let off = seen.contains { k, a in
                        guard let b = settled[k] else { return true }
                        return zip(a, b).contains { abs($0 - $1) > 1 } || abs(a[2] - a[7]) > 1.5
                    } || seen.count != settled.count
                    if off { bad += 1 }
                    rows.append(["step": name, "shifted": off, "seen": seen, "settled": settled])
                    step()
                }
            }
        }
        step()
    }

    /// What using the app costs while the board is on screen: the app's shared state changes (a session moves, a toast,
    /// a nudge) and the mouse moves over the list. Each change is timed until the window has laid out and drawn again.
    static func churn(_ w: NSWindow, _ m: AppModel, out: String) {
        var model: [Double] = [], hover: [Double] = []
        var n = 0
        let cv = w.contentView!
        func frame(_ change: () -> Void) -> Double {
            let t0 = CFAbsoluteTimeGetCurrent()
            change()
            w.contentView?.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            return (CFAbsoluteTimeGetCurrent() - t0) * 1000
        }
        func move(_ p: NSPoint) {
            if let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { w.sendEvent(e) }
        }
        func step() {
            if n < 120 {
                model.append(frame { m.objectWillChange.send() })
            } else if n < 180 {
                // Down the board list, 12 pt at a time: rows light up and go dark under the pointer.
                let y = cv.bounds.height - 220 - CGFloat(n - 120) * 12
                hover.append(frame { move(NSPoint(x: 300, y: y)) })
            } else { finish(); return }
            n += 1
            DispatchQueue.main.async { step() }
        }
        func stats(_ t: [Double]) -> [String: Any] {
            let s = t.sorted(); let avg = t.reduce(0, +) / Double(max(t.count, 1))
            return ["avgMs": (avg * 10).rounded() / 10, "p95Ms": ((s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.95))]) * 10).rounded() / 10,
                    "maxMs": ((s.last ?? 0) * 10).rounded() / 10]
        }
        func finish() {
            let a = stats(model), b = stats(hover)
            let r: [String: Any] = ["modelAvgMs": a["avgMs"]!, "modelP95Ms": a["p95Ms"]!, "modelMaxMs": a["maxMs"]!,
                                    "hoverAvgMs": b["avgMs"]!, "hoverP95Ms": b["p95Ms"]!, "hoverMaxMs": b["maxMs"]!]
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) { try? d.write(to: URL(fileURLWithPath: out)) }
            NSLog("churn-bench: \(r)")
            NSApp.terminate(nil)
        }
        step()
    }

    /// ⌘K (palette) or ⌘N (New request), opened 5 times as the shortcut does (the first is cold). Per open: `openMs` = the
    /// flag set until the window has laid out and drawn it; `readyMs` = until its text field holds the keyboard (you can
    /// type); then 8 keys typed into it, each timed until the window has drawn again (the palette searches per key).
    static func overlay(_ w: NSWindow, _ m: AppModel, kind: String, out: String) {
        let palette = kind == "cmdk"
        func setOpen(_ on: Bool) { if palette { m.paletteOpen = on } else { m.requestOpen = on } }
        func draw() { w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded() }
        func ms(_ t0: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - t0) * 1000 }
        var open: [Double] = [], ready: [Double] = [], keys: [Double] = []
        var round = 0
        let word = palette ? "roadmap " : "The expo"
        func field() -> NSTextView? {
            guard let tv = w.firstResponder as? NSTextView, tv.isFieldEditor || tv.enclosingScrollView != nil else { return nil }
            return tv
        }
        func step() {
            guard round < 5 else { finish(); return }
            round += 1
            let t0 = CFAbsoluteTimeGetCurrent()
            setOpen(true); draw()
            open.append(ms(t0))
            // Poll every turn of the main loop (as fast as a person could start typing) until the field has the keyboard.
            func waitReady(_ n: Int) {
                if let tv = field() {
                    ready.append(ms(t0))
                    type(tv, Array(word), 0)
                } else if n > 400 { NSLog("\(kind)-bench: the field never took the keyboard"); ready.append(ms(t0)); close() }
                else { DispatchQueue.main.async { waitReady(n + 1) } }
            }
            DispatchQueue.main.async { waitReady(0) }
        }
        func type(_ tv: NSTextView, _ cs: [Character], _ i: Int) {
            guard i < cs.count else { close(); return }
            let t0 = CFAbsoluteTimeGetCurrent()
            tv.insertText(String(cs[i]), replacementRange: NSRange(location: NSNotFound, length: 0))
            draw()
            // SwiftUI applies the text (and the palette's search) on the next turn: time until that frame is drawn too.
            DispatchQueue.main.async {
                draw(); keys.append(ms(t0))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { type(tv, cs, i + 1) }
            }
        }
        func close() {
            if !palette { m.requestSeed = "" }
            setOpen(false); draw()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { step() }
        }
        func r1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        func avg(_ t: [Double]) -> Double { r1(t.reduce(0, +) / Double(max(t.count, 1))) }
        func finish() {
            let k = keys.sorted()
            let r: [String: Any] = ["coldOpenMs": r1(open.first ?? 0), "openMs": avg(Array(open.dropFirst())),
                                    "coldReadyMs": r1(ready.first ?? 0), "readyMs": avg(Array(ready.dropFirst())),
                                    "keyAvgMs": avg(keys), "keyP95Ms": r1(k.isEmpty ? 0 : k[min(k.count - 1, Int(Double(k.count) * 0.95))]),
                                    "keyMaxMs": r1(k.last ?? 0), "opens": open.count, "keys": keys.count]
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) { try? d.write(to: URL(fileURLWithPath: out)) }
            NSLog("\(kind)-bench: \(r)")
            NSApp.terminate(nil)
        }
        step()
    }

    static func click(_ w: NSWindow, x: Double, y: Double, flags: NSEvent.ModifierFlags = []) {
        guard let cv = w.contentView else { return }
        let p = NSPoint(x: x, y: cv.bounds.height - y)          // content coords are bottom-up
        if !flags.isEmpty, let f = NSEvent.keyEvent(with: .flagsChanged, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55) {
            NSApp.sendEvent(f)
        }
        func send(_ type: NSEvent.EventType) {
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                w.sendEvent(e)
            }
        }
        // Press, then release 60 ms later, as a finger does (tap gestures ignore a press and release in the same instant).
        send(.leftMouseDown)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { send(.leftMouseUp) }
        NSLog("click: \(x), \(y)")
    }

    /// A vertical mouse drag in 12 steps, as a person would do it.
    static func drag(_ w: NSWindow, x: Double, y: Double, dy: Double) {
        guard let cv = w.contentView else { return }
        func send(_ type: NSEvent.EventType, _ yy: Double, _ clicks: Int = 1) {
            if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: cv.bounds.height - yy), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: clicks, pressure: 1) { w.sendEvent(e) }
        }
        NSLog("drag: \(x), \(y) by \(dy)")
        if dy == 0 { for n in 1...2 { send(.leftMouseDown, y, n); send(.leftMouseUp, y, n) }; return }
        send(.leftMouseDown, y)
        for n in 1...12 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(n)) { send(.leftMouseDragged, y + dy * Double(n) / 12) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { send(.leftMouseUp, y + dy) }
    }
}

/// Chapters folded to one line on the roadmap, per project, remembered in the app's settings.
@MainActor
final class ChapterFolds {
    static let shared = ChapterFolds()
    /// Read from settings once per project.
    private var folded: [String: Set<String>] = [:]
    private func key(_ project: String) -> String { "collapsedChapters-" + project }
    private func load(_ project: String) -> Set<String> {
        if let f = folded[project] { return f }
        // Older builds saved it under "collapsedChapters.<id>".
        let raw = Prefs.store.string(forKey: key(project)) ?? Prefs.store.string(forKey: "collapsedChapters." + project) ?? ""
        let s = Set(raw.split(separator: "\n").map(String.init))
        folded[project] = s
        return s
    }
    /// `default`: how a chapter starts when you never folded or opened it (shipped chapters start as one line).
    /// "!slug" remembers a chapter you opened yourself, so it stays open against that default.
    func isFolded(_ project: String, _ slug: String, default d: Bool = false) -> Bool {
        let s = load(project)
        return s.contains(slug) ? true : s.contains("!" + slug) ? false : d
    }
    /// How many times this chapter's fold was set in this run: a row keeps its own click only while this has not moved
    /// (a jump to a key result opens its chapter from outside the row).
    private var revs: [String: Int] = [:]
    func rev(_ project: String, _ slug: String) -> Int { revs[project + "/" + slug] ?? 0 }
    func set(_ project: String, _ slug: String, folded on: Bool) {
        revs[project + "/" + slug, default: 0] += 1
        var s = load(project)
        if on { s.insert(slug); s.remove("!" + slug) } else { s.remove(slug); s.insert("!" + slug) }
        folded[project] = s
        Prefs.store.set(s.sorted().joined(separator: "\n"), forKey: key(project))
    }
}
