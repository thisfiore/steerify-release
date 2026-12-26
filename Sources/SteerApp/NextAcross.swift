import AppKit
import SwiftUI

/// ⌘J across projects (request r261123-100223, choice next-cross-order).
/// It walks what only you can do: every choice to make, every card to test, and the sessions stuck until you answer or
/// press Go on (request r261224-124414). Work to start (START), drafts and roadmap items are in Ready, never here.
/// Order: items of a focused chapter (any project, BoardStore.inFocus) first, then this project, then the other projects.
/// Only the user's own move (⌘J, a click) changes the project in the window.
struct NextEntry: Identifiable {
    var id: String { projectId + "|" + step.ref }
    let projectId: String
    let projectName: String
    let step: NextStep
    let focused: Bool
}

extension AppModel {
    /// Everything urgent that waits on you, in every project of the switcher, in ⌘J order.
    func nextAcross() -> [NextEntry] {
        TurnMemo.get("nextAcross:" + (selectedProjectId ?? "")) {
            let here = selectedProjectId
            var all: [NextEntry] = []
            for p in switcherProjects {
                let b = board(for: p)
                for s in jumpSteps(p) {
                    all.append(NextEntry(projectId: p.id, projectName: p.name, step: s, focused: b.inFocus(s.ref)))
                }
            }
            func tier(_ e: NextEntry) -> Int { e.focused ? 0 : e.projectId == here ? 1 : 2 }
            let order = Dictionary(uniqueKeysWithValues: switcherProjects.enumerated().map { ($1.id, $0) })
            return all.sorted { a, b in
                if tier(a) != tier(b) { return tier(a) < tier(b) }
                if a.step.score != b.step.score { return a.step.score > b.step.score }
                if (a.projectId == here) != (b.projectId == here) { return a.projectId == here }
                return (order[a.projectId] ?? 99) < (order[b.projectId] ?? 99)
            }
        }
    }

    /// One project's part of the ⌘J walk. A deck is one step, however many of its pages are open.
    func jumpSteps(_ p: Project) -> [NextStep] { TurnMemo.get("jump:" + p.id) { computeJumpSteps(p) } }
    private func computeJumpSteps(_ p: Project) -> [NextStep] {
        let b = board(for: p)
        var out: [NextStep] = [], seen = Set<String>()
        func add(_ n: NextStep) { if seen.insert(n.ref).inserted { out.append(n) } }
        // A deck you started and did not confirm: Claude has heard nothing yet.
        for dk in b.decks where b.deckSent(dk) == nil && b.deckPicked(dk) > 0 {
            let all = b.deckPicked(dk) == b.pages(of: dk).count
            add(NextStep(ref: "deck:" + dk.id, title: dk.title, reason: all ? "deck to confirm" : "deck to pick", score: 70, jump: true))
        }
        for s in nextSteps(p) where s.jump {
            if s.ref.hasPrefix("choice:"), s.score < 100, let dk = b.decisions.first(where: { "choice:" + $0.id == s.ref })?.deck.flatMap(b.deck) {
                add(NextStep(ref: "deck:" + dk.id, title: dk.title, reason: "deck to pick", score: s.score, jump: true))
            } else { add(s) }
        }
        for s in sessions(of: p.id) where s.running && s.status == .idle {
            if case .next? = outlook(s) { add(NextStep(ref: "session:\(s.id)", title: s.title, reason: "stopped · press Go on", score: 95, jump: true)) }
        }
        return out
    }

    /// What ⌘J goes to now: the first one not visited in this walk.
    func nextUp() -> NextEntry? {
        let list = nextAcross()
        return list.first { !nextSeen.contains($0.id) } ?? list.first
    }

    /// ⌘J: go to the next thing that waits on you, in whatever project it is (the only way ⌘J changes project).
    func jumpNext() {
        let list = nextAcross()
        guard !list.isEmpty else { return }
        nextSeen.formIntersection(Set(list.map(\.id)))        // drop what is gone
        if list.allSatisfy({ nextSeen.contains($0.id) }) { nextSeen = [] }   // walked them all: start again
        guard let e = list.first(where: { !nextSeen.contains($0.id) }) else { return }
        let i = list.firstIndex { $0.id == e.id } ?? 0
        nextSeen.insert(e.id)
        go(e, position: "\(i + 1)/\(list.count)")
    }

    /// Test hook: `--background --jump-list [s]`: print what ⌘J walks, in order, and the item open full screen, then quit.
    func jumpTestHook() {
        let a = CommandLine.arguments
        guard a.contains("--background"), let i = a.firstIndex(of: "--jump-list") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + ((i + 1 < a.count ? Double(a[i + 1]) : nil) ?? 3)) { [weak self] in
            guard let self else { exit(1) }
            print("jump: " + self.nextAcross().map { "\($0.step.ref)=\(NextUp.tag($0.step.reason))" }.joined(separator: " "))
            print("open: \(self.preview?.ref ?? "none")")
            print("pill: \(NextUp.value(self.nextUp(), of: self.nextAcross().count) ?? "quiet")")
            fflush(stdout); exit(0)
        }
    }

    /// Open one entry (from ⌘J or the list): switch project if it is elsewhere, and say so.
    func go(_ e: NextEntry, position: String? = nil) {
        let moved = e.projectId != selectedProjectId
        let reason = e.step.reason.prefix(1).uppercased() + e.step.reason.dropFirst()
        let head = position.map { "⌘J \($0)" } ?? "⌘J"
        showToast("\(head) · \(moved ? "now in \(e.projectName) · " : "")\(e.focused ? "★ " : "")\(reason)", projectId: e.projectId, ref: e.step.ref)
        if e.step.ref.hasPrefix("session:"), let id = UUID(uuidString: String(e.step.ref.dropFirst(8))) {
            selectedProjectId = e.projectId
            selectedSession[e.projectId] = id; return
        }
        openCombo(projectId: e.projectId, ref: e.step.ref, startNew: false)
    }

    /// The user is typing (a text field or the terminal has the keyboard): don't move the board under them.
    var userIsTyping: Bool {
        guard let r = NSApp.keyWindow?.firstResponder else { return false }
        return r is NSTextView || String(describing: type(of: r)).contains("Terminal")
    }

    /// A Claude session added an item (choice, chapter draft): show it only if it is in the project on screen
    /// and you are not typing. Another project never takes the window (request r261123-100223).
    func revealFromClaude(projectId: String, ref: String) {
        guard projectId == selectedProjectId, !userIsTyping else { return }
        // You are reviewing (clicked, typed or scrolled in the last 30 s): stay where you are; the toast still offers
        // the jump. A session finishing in the background used to pull you out of Choices › Open mid-review.
        guard Date().timeIntervalSince(UserActivity.last) > 30 else { return }
        focusItem(projectId: projectId, ref: ref)
    }
}

/// The ⌘J list on hover: grouped Focus · this project · each other project, with each project's icon.
struct NextAcrossList: View {
    @EnvironmentObject var model: AppModel
    var close: () -> Void
    var body: some View {
        let list = model.nextAcross()
        let here = model.selectedProjectId
        let up = model.nextUp()?.id
        let focus = list.filter(\.focused)
        let rest = list.filter { !$0.focused }
        var groups: [(title: String, pid: String?, items: [NextEntry])] = []
        if !focus.isEmpty { groups.append(("★ FOCUS", nil, focus)) }
        var seen: [String] = []
        for e in rest where !seen.contains(e.projectId) { seen.append(e.projectId) }
        for pid in seen {
            let items = rest.filter { $0.projectId == pid }
            groups.append(((items[0].projectName + (pid == here ? " · here" : "")).uppercased(), pid, items))
        }
        return VStack(alignment: .leading, spacing: 2) {
            if list.isEmpty {
                Text("Nothing to choose or test").font(.system(size: S(12))).foregroundStyle(Brand.mute).padding(8)
            }
            ForEach(groups, id: \.title) { g in
                HStack(spacing: 6) {
                    if let pid = g.pid, let p = model.projects.first(where: { $0.id == pid }) {
                        PixelAvatar(name: p.name, size: 14, projectId: p.id)
                    }
                    Text(g.title).font(Brand.label(9)).tracking(0.6).foregroundStyle(g.pid == nil ? Brand.amber : Brand.mute)
                }.padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                ForEach(g.items) { e in
                    Button { close(); model.nextSeen.insert(e.id); model.go(e) } label: {
                        HStack(spacing: 8) {
                            if g.pid == nil { PixelAvatar(name: e.projectName, size: 14, projectId: e.projectId) }
                            Text(NextUp.tag(e.step.reason)).font(Brand.label(8)).tracking(0.5).foregroundStyle(Brand.amber)
                                .frame(width: S(52), alignment: .leading)
                            Text(e.step.title).font(.system(size: S(12))).foregroundStyle(Brand.ink).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 9).fill(e.id == up ? Brand.amber.opacity(0.16) : .clear))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .help("\(e.projectName) · \(e.step.reason)")
                }
            }
            Divider().padding(.top, 4)
            Text("Choices, tests and sessions stuck on you · work to start is in Ready")
                .font(.system(size: S(10.5))).foregroundStyle(Brand.mute).padding(.horizontal, 8).padding(.vertical, 4)
        }
        .padding(6).frame(width: S(380))
    }
}

/// When you last used the app (click, key, scroll): Claude's own jumps wait while you are at work.
enum UserActivity {
    nonisolated(unsafe) static var last = Date.distantPast
    nonisolated(unsafe) private static var monitor: Any?
    @MainActor static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { e in
            last = Date(); return e
        }
    }
}
