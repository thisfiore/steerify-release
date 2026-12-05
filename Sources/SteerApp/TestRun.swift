import SwiftUI

/// The result of an automated test run, drawn by Steerify in the picture box of a To test row (request r261202-184004):
/// never a screenshot of a terminal. From a test's `result` in delivered.json:
///   {cmd?, passed, failed?, skipped?, seconds?, before?: {passed?, failed?, error?}, suites?: [{name, passed?, failed?, skipped?}]}
struct TestRun: Hashable {
    struct Suite: Hashable { let name: String; let passed: Int; let failed: Int; let skipped: Int }
    struct Before: Hashable { let passed: Int; let failed: Int; let error: String? }
    let cmd: String?
    let passed: Int, failed: Int, skipped: Int
    let seconds: Double?
    let before: Before?
    let suites: [Suite]

    var total: Int { passed + failed + skipped }
    var green: Bool { failed == 0 && passed > 0 }

    init?(_ raw: Any?) {
        guard let r = raw as? [String: Any], let p = Self.int(r["passed"]) else { return nil }
        passed = p; failed = Self.int(r["failed"]) ?? 0; skipped = Self.int(r["skipped"]) ?? 0
        guard passed + failed + skipped > 0 else { return nil }
        cmd = (r["cmd"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        seconds = (r["seconds"] as? NSNumber)?.doubleValue
        before = (r["before"] as? [String: Any]).map {
            Before(passed: Self.int($0["passed"]) ?? 0, failed: Self.int($0["failed"]) ?? 0, error: ($0["error"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        // Failed suites first: they are what you look for. The rest keep their order.
        let all = (r["suites"] as? [[String: Any]] ?? []).compactMap { s -> Suite? in
            guard let n = s["name"] as? String, !n.isEmpty else { return nil }
            return Suite(name: n, passed: Self.int(s["passed"]) ?? 0, failed: Self.int(s["failed"]) ?? 0, skipped: Self.int(s["skipped"]) ?? 0)
        }
        suites = all.filter { $0.failed > 0 } + all.filter { $0.failed == 0 }
    }
    private static func int(_ v: Any?) -> Int? { (v as? NSNumber).map { max(0, $0.intValue) } }

    /// "tests/formats/campaign-notes.test.js" → "campaign-notes": the file name says it, the folder repeats.
    static func short(_ n: String) -> String {
        let f = n.split(separator: "/").last.map(String.init) ?? n
        for e in [".test.", ".spec."] { if let r = f.range(of: e) { return String(f[..<r.lowerBound]) } }
        return f
    }

    /// What is wrong with a `result` (MCP deliver); nil = fine.
    static func problem(_ raw: Any) -> String? {
        guard let r = raw as? [String: Any] else { return "result must be an object: {cmd, passed, failed, suites: [{name, passed, failed}]}" }
        guard let t = TestRun(r) else { return "result needs passed (a number), and at least one test run" }
        if t.failed == 0, t.suites.contains(where: { $0.failed > 0 }) { return "result says 0 failed but a suite has failures" }
        return nil
    }
}

/// Score on the left, every suite on the right; fills the box it is given.
struct TestRunPanel: View {
    let run: TestRun
    var compact = false              // the grid tile: score only
    var onOpen: (() -> Void)? = nil  // the tile: opens the full card
    @State private var all = false

    private var color: Color { run.green ? Brand.green : run.failed > 0 ? Brand.red : Brand.amber }

    var body: some View {
        HStack(alignment: .center, spacing: S(18)) {
            score.frame(maxWidth: run.suites.isEmpty || compact ? .infinity : S(150))
            if !compact, !run.suites.isEmpty {
                Rectangle().fill(Brand.line).frame(width: 1)
                suiteGrid
            }
        }
        .padding(S(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.black))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(color.opacity(0.3)))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .onTapGesture { if let onOpen { onOpen() } else if !run.suites.isEmpty { all = true } }
        .popover(isPresented: $all, arrowEdge: .trailing) { fullList }
        .help(run.cmd ?? "")
    }

    private var score: some View {
        VStack(spacing: S(8)) {
            ring
            Text(run.green ? (run.skipped > 0 ? "NONE FAILED" : "ALL GREEN") : run.failed > 0 ? "\(run.failed) FAILED" : "NOTHING RAN")
                .font(Brand.label(9)).tracking(0.8).foregroundStyle(color)
            let facts = [run.suites.isEmpty ? nil : "\(run.suites.count) suite\(run.suites.count == 1 ? "" : "s")", run.skipped > 0 ? "\(run.skipped) skipped" : nil,
                         run.seconds.map { $0 < 60 ? String(format: "%.1f s", $0) : "\(Int($0) / 60) min \(Int($0) % 60) s" }].compactMap { $0 }
            if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.system(size: S(11.5))).foregroundStyle(Brand.ink.opacity(0.85)).lineLimit(2).multilineTextAlignment(.center) }
            if let b = run.before, !compact {
                VStack(spacing: 2) {
                    (Text("Before ").foregroundStyle(Brand.mute)
                     + Text(b.failed > 0 ? "\(b.failed) failed" : "\(b.passed) passed").foregroundStyle(b.failed > 0 ? Brand.red : Brand.green).bold())
                        .font(.system(size: S(11.5)))
                    if let e = b.error {
                        Text(e).font(.system(size: S(10.5), design: .monospaced)).foregroundStyle(Brand.red.opacity(0.85))
                            .lineLimit(3).multilineTextAlignment(.center).help(e)
                    }
                }
            }
        }
    }

    private var ring: some View {
        let d = S(compact ? 84 : 104), w = S(8)
        // A few failures among hundreds still show: at least 4% of the ring.
        let bad = run.failed == 0 ? 0 : max(0.04, CGFloat(run.failed) / CGFloat(run.total))
        let good = min(CGFloat(run.passed) / CGFloat(run.total), 1 - bad)
        return ZStack {
            Circle().stroke(Brand.line, lineWidth: w)
            Circle().trim(from: 0, to: good).stroke(Brand.green, style: StrokeStyle(lineWidth: w)).rotationEffect(.degrees(-90))
            Circle().trim(from: good, to: good + bad)
                .stroke(Brand.red, style: StrokeStyle(lineWidth: w)).rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(run.passed)").font(.system(size: S(compact ? 22 : 28), weight: .heavy)).monospacedDigit().foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("of \(run.total)").font(.system(size: S(11))).foregroundStyle(Brand.mute)
            }.padding(.horizontal, w)
        }
        .frame(width: d, height: d)
    }

    /// As many suites as fit, in columns; a "+N more" cell opens the rest.
    private var suiteGrid: some View {
        GeometryReader { g in
            let row = S(18), fit = max(1, Int(g.size.height / row))
            let cols = max(1, min(run.suites.count <= fit ? 1 : run.suites.count <= fit * 2 ? 2 : 3, Int(g.size.width / S(120))))
            let rows = min(fit, (run.suites.count + cols - 1) / cols)     // even columns
            let room = rows * cols
            let shown = run.suites.count <= room ? run.suites.count : room - 1
            let w = (g.size.width - CGFloat(cols - 1) * 10) / CGFloat(cols)
            HStack(alignment: .top, spacing: 10) {
                ForEach(0..<cols, id: \.self) { c in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<rows, id: \.self) { r in
                            let i = c * rows + r
                            if i < shown { SuiteLine(suite: run.suites[i], count: cols == 1).frame(height: row) }
                            else if i == shown, shown < run.suites.count {
                                Text("+\(run.suites.count - shown) more").font(.system(size: S(11), weight: .semibold)).foregroundStyle(Brand.blue).frame(height: row)
                            }
                        }
                    }.frame(width: w, alignment: .leading)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    private var fullList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let c = run.cmd { Text(c).font(.system(size: S(11.5), design: .monospaced)).foregroundStyle(Brand.mute).textSelection(.enabled) }
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(run.suites.enumerated()), id: \.offset) { _, s in SuiteLine(suite: s, count: true, full: true) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(S(420), CGFloat(run.suites.count) * S(21) + 4))
        }
        .padding(14).frame(width: S(420)).background(Brand.panel)
    }
}

private struct SuiteLine: View {
    let suite: TestRun.Suite
    let count: Bool
    var full = false
    var body: some View {
        let bad = suite.failed > 0, skip = !bad && suite.passed == 0 && suite.skipped > 0
        let c = bad ? Brand.red : skip ? Brand.mute : Brand.green
        HStack(spacing: 6) {
            Image(systemName: bad ? "xmark" : skip ? "minus" : "checkmark").font(.system(size: S(8.5), weight: .heavy)).foregroundStyle(c).frame(width: S(10))
            Text(full ? suite.name : TestRun.short(suite.name)).font(.system(size: S(11.5))).foregroundStyle(bad ? Brand.red : Brand.ink.opacity(0.9))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            let n = suite.passed + suite.failed + suite.skipped
            if count, n > 0 {
                Text(bad ? "\(suite.failed) of \(n) failed" : skip ? "skipped" : "\(suite.passed)").font(.system(size: S(11))).monospacedDigit().foregroundStyle(bad ? Brand.red : Brand.mute)
            }
        }
        .help(suite.name)
    }
}
