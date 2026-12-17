import SwiftUI

// MARK: - The step of a session (choice session-card-steps, pick A: thin strip + step word; request r261217-105952)
//
// Where a session's work is, as on the landing: Request → Choose → Build → Test → Ship, then Live. Read from the board
// (open choice, To test, your verdict, live), never guessed from the chat; only the colour also looks at the session:
// amber = your move, blue = Claude is on it, grey = stopped and nothing waits on you, green = live.
// A task has three steps (run, check, done). A session without a board item has none.

struct SessionStep: Equatable {
    enum Who: String { case you, claude, off, live }
    let word: String
    let at: Int          // the current segment, 0-based
    let of: Int
    var who: Who

    var color: Color { switch who { case .you: return Brand.amber; case .claude: return Brand.blue; case .live: return Brand.green; case .off: return Brand.mute } }
    var help: String {
        let w = who == .you ? "your move" : who == .claude ? "Claude is on it" : who == .live ? "done" : "stopped, nothing waits on you"
        return who == .live ? word : "Step \(at + 1) of \(of) · \(word): \(w)"
    }
}

/// The step as the board alone tells it; `you` = it waits on you there.
struct BoardStep: Equatable {
    enum Phase: Int { case request, choose, build, test, ship, live }
    let phase: Phase
    var you = false
    var refine = false     // your note sent it back to Build
}

extension BoardStore {
    /// The step of the work these items are about (nil: nothing to say, e.g. a discarded request).
    func step(of refs: [String]) -> BoardStep? {
        guard !refs.isEmpty else { return nil }
        return memoized("step:" + refs.joined(separator: "|")) { computeStep(refs) }
    }
    private func computeStep(_ refs: [String]) -> BoardStep? {
        // What waits on you, exactly as the session's own button says it ("Test →", "Answer →", "Release →").
        if let t = yourTurn(of: refs) {
            switch t.tab {
            case .test: return BoardStep(phase: .test, you: true)
            case .choice: return BoardStep(phase: .choose, you: true)
            case .release: return BoardStep(phase: .ship, you: true)
            default: break
            }
        }
        var all = Set<String>()
        for r in refs { all.formUnion(thread(of: r)) }
        let tests = ships.filter { all.contains("test:" + $0.id) }
        if !tests.isEmpty {
            if tests.contains(where: { shipState($0) == .waiting }) { return BoardStep(phase: .build, refine: true) }
            if tests.contains(where: { shipState($0) == .afterRelease }) { return BoardStep(phase: .ship, you: true) }
            return BoardStep(phase: tests.allSatisfy { $0.status == "live" } ? .live : .build)
        }
        let requests = RequestLog.cached(project.boardDir).filter { all.contains("request:" + $0.id) }
        if let r = requests.first, refs.contains("request:" + r.id), r.status == "discarded" { return nil }
        if refs.allSatisfy(isFinished) { return BoardStep(phase: .live) }
        if decisions.contains(where: { all.contains("choice:" + $0.id) && isDecided($0) }) { return BoardStep(phase: .build) }
        // Only a request starts at Request: until it became something (a key result, an approved chapter).
        guard refs.allSatisfy({ $0.hasPrefix("request:") }) else { return BoardStep(phase: .build) }
        let became = requests.flatMap(\.became).filter { $0.hasPrefix("road:") || $0.hasPrefix("track:") }
        guard !became.isEmpty else { return BoardStep(phase: .request) }
        // A drafted chapter waits for your OK before anything is built.
        let drafts = Set(chapters.filter(\.draft).map { "track:" + BoardFiles.slug($0.name) })
        if became.allSatisfy(drafts.contains) { return BoardStep(phase: .choose, you: true) }
        return BoardStep(phase: .build)
    }
}

extension AppModel {
    /// The step shown on a session, everywhere the same (cards, rows, list, tabs, menu bar, iPhone).
    func step(_ s: TerminalSession) -> SessionStep? {
        TurnMemo.get("step:\(s.id)") { SessionStepBox(v: computeSessionStep(s)) }.v
    }
    private struct SessionStepBox { let v: SessionStep? }

    private func computeSessionStep(_ s: TerminalSession) -> SessionStep? {
        guard s.kind == .claude, let item = s.item, !["setup", "past"].contains(item.kind),
              let p = projects.first(where: { $0.id == s.projectId }) else { return nil }
        let refs = [item.ref] + s.alsoRefs
        if let t = taskId(of: refs, in: p) { return taskStep(t, s, in: p) }
        if item.kind == "release" {
            if isReleased(s) { return SessionStep(word: "Live", at: 4, of: 5, who: .live) }
            return SessionStep(word: "Ship", at: 4, of: 5, who: mover(s))
        }
        guard let b = board(for: p).step(of: refs) else { return nil }
        if b.phase == .live { return SessionStep(word: "Live", at: 4, of: 5, who: .live) }
        let word = b.refine ? "Refine" : ["Request", "Choose", "Build", "Test", "Ship"][b.phase.rawValue]
        // Yours on the board, unless a release is shipping it right now.
        let who: SessionStep.Who = b.you ? (handedOff(s) ? .claude : .you) : mover(s)
        return SessionStep(word: word, at: b.phase.rawValue, of: 5, who: who)
    }

    /// Who moves next on a step that is Claude's: Claude while it works, you when it asks you, nobody when it stopped.
    private func mover(_ s: TerminalSession) -> SessionStep.Who {
        guard s.running else { return .off }
        switch s.status {
        case .working, .starting: return .claude
        case .waiting: return .you
        case .ended: return .off
        case .idle:
            switch outlook(s) { case .ask?, .next?: return .you; case .shells?: return .claude; default: return .off }
        }
    }

    /// A task session, or a request that became a task.
    private func taskId(of refs: [String], in p: Project) -> String? {
        if let t = refs.first(where: { $0.hasPrefix("task:") }) { return String(t.dropFirst(5)) }
        let log = RequestLog.cached(p.boardDir)
        for r in refs where r.hasPrefix("request:") {
            if let t = log.first(where: { $0.id == r.dropFirst(8) })?.became.first(where: { $0.hasPrefix("task:") }) { return String(t.dropFirst(5)) }
        }
        return nil
    }
    private func taskStep(_ id: String, _ s: TerminalSession, in p: Project) -> SessionStep {
        let runs = TaskStore.load(p.boardDir).runs.filter { $0.task == id }
        let run = runs.last { $0.session == s.claudeId } ?? runs.max { $0.started < $1.started }
        switch run?.status {
        case "done"?, "noresult"?: return SessionStep(word: "Check", at: 1, of: 3, who: .you)
        case "ok"?: return SessionStep(word: "Done", at: 2, of: 3, who: .live)
        default: return SessionStep(word: "Run", at: 0, of: 3, who: mover(s))
        }
    }
}

// MARK: - Drawn (design system: Step strip)

/// The step's word in pixel caps, in the colour of who moves.
struct StepWord: View {
    let step: SessionStep
    var body: some View {
        Text(step.word.uppercased()).font(Brand.label(8)).tracking(0.6).foregroundStyle(step.color).lineLimit(1).fixedSize().help(step.help)
    }
}

/// The steps as segments: a thin full-width strip on a card, small squares on a row (`mini`).
struct StepStrip: View {
    let step: SessionStep
    var mini = false
    var body: some View {
        HStack(spacing: mini ? 2 : 3) {
            ForEach(0..<step.of, id: \.self) { i in
                if mini { Rectangle().fill(fill(i)).frame(width: 8, height: 8) }
                else { RoundedRectangle(cornerRadius: 1).fill(fill(i)).frame(maxWidth: .infinity).frame(height: 5) }
            }
        }
        .fixedSize(horizontal: mini, vertical: true)
        .help(step.help)
        .accessibilityElement().accessibilityLabel(step.help)
    }
    private func fill(_ i: Int) -> Color {
        if step.who == .live { return Brand.green }
        if i < step.at { return Brand.green.opacity(0.45) }
        if i > step.at { return Brand.line }
        return step.who == .off ? Brand.line2 : step.color
    }
}

// MARK: - Test hook: `Steerify --step-check <workspace folder>`: the step the board gives every linked conversation.
enum SessionStepCheck {
    @MainActor static func run(_ folder: String) {
        guard let p = ProjectStore.read(folder) else { print("no steerify.json in \(folder)"); return }
        let b = BoardStore(project: Project(id: p.id, name: p.name, boardDir: p.boardDir, port: 0, repos: p.repos))
        var refs: [String: [String]] = [:], order: [String] = []
        for l in b.links { if refs[l.claudeSession] == nil { order.append(l.claudeSession) }; refs[l.claudeSession, default: []].append(l.item) }
        for c in order.reversed() {
            let r = refs[c]!, s = b.step(of: r), t = b.yourTurn(of: r)
            print("\(s.map { "\($0.phase)" + ($0.you ? " YOU" : "") + ($0.refine ? " refine" : "") } ?? "-")\t\(t?.verb ?? "-")\t\(r.prefix(3).joined(separator: " "))")
        }
        fflush(stdout)
    }
}
