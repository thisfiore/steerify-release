import SwiftUI

// MARK: - Local done, prod next (request r261217-122334)
//
// A delivery with a local and a prod test has two moments for you. Once every local test is Looks right, the local
// part folds into one line and the OK ships it (the session that built it is told it may go on); once it is live the
// card is a prod card: green, only the prod test open, and Looks right on it closes it.

struct TestPhase {
    let local: [Int], prod: [Int]     // indices in item.tests
    let localOK: Int                  // local tests marked Looks right
    let localDone: Bool               // nothing left to do on the local ones
    let live: Bool
    /// Local done, not out yet: your OK is what it waits for.
    var readyToShip: Bool { localDone && !live }
    /// Out: only the prod test is left.
    var prodNow: Bool { localDone && live }
}

extension BoardStore {
    /// nil when the delivery has no prod test next to local ones (nothing to fold).
    func testPhase(_ s: ShipItem) -> TestPhase? {
        let prod = s.tests.indices.filter { s.tests[$0].prod }, local = s.tests.indices.filter { !s.tests[$0].prod }
        guard !prod.isEmpty, !local.isEmpty else { return nil }
        let fb = testFeedback(s), refined = testRefines(s), live = s.status == "live"
        let ok = local.filter { fb[$0]?.ok == true && !refined.contains($0) }.count
        // Live: the local tests had their moment before the release; only one sent back keeps them open.
        let done = live ? refined.isDisjoint(with: local) : ok == local.count
        return TestPhase(local: local, prod: prod, localOK: ok, localDone: done, live: live)
    }

    /// Live and every prod test is Looks right, nothing sent back: closed, also when you never pressed the card's OK.
    func prodChecked(_ s: ShipItem) -> Bool {
        s.status == "live" && s.tests.contains(where: \.prod) && !prodPending(s) && testRefines(s).isEmpty
    }
}

extension BoardStore {
    /// Your OK on a card. When only the prod test is left, the OK is its Looks right, and closes the card.
    func okShip(_ s: ShipItem) {
        if let ph = testPhase(s), ph.prodNow, testRefines(s).isEmpty {
            setShipAnswer(s, tests: Dictionary(uniqueKeysWithValues: ph.prod.map { ($0, ["ok": true]) }), pick: "ok", note: nil)
        } else { setShip(s, pick: "ok") }
    }
}

extension AppModel {
    /// "OK · ship it": your OK, and the go-ahead for the release. The live session that built it hears it by itself
    /// (evaluateNudges); without one the ship sheet opens, or its conversation resumes on the release.
    func authoriseShip(_ s: ShipItem, in p: Project) {
        let b = board(for: p), ref = "test:" + s.id
        b.setShip(s, pick: "ok")
        if let live = liveSession(for: ref, in: p), autoPing(p) {
            showToast("OK: “\(live.title)” ships it" + (live.status == .idle ? " in a moment" : " when it stops"))
        } else if !askShip(item: s, in: p), var r = ItemRef(ref: ref) {
            r.title = s.title; r.area = s.area
            start(projectId: p.id, item: r, intent: .release)
            nudges.filter { $0.projectId == p.id && $0.ref == ref }.forEach(markHandled)
        }
    }

    /// Said to the session with a release: the OK is the authorisation, and what happens to the prod test.
    func shipHint(_ ref: String, intent: Intent, in p: Project) -> String? {
        guard intent == .release, ref.hasPrefix("test:"), let s = board(for: p).ships.first(where: { "test:" + $0.id == ref }),
              board(for: p).shipPick(s) == "ok", s.status != "live" else { return nil }
        return "\(ref): the user pressed OK: this authorises you to ship it now, as the project's release flow says; don't ask again."
            + (s.tests.contains(where: \.prod) ? " Once live, re-deliver it with status live, keepVerdict true: its prod test then comes back to the user." : "")
    }
}

/// One line for a part of the tests that needs nothing from you now: the local tests once done, the prod one until live.
struct TestPhaseRow: View {
    let icon: String
    let tag: String
    let text: String
    let detail: String
    let color: Color
    var open: Binding<Bool>? = nil
    var body: some View {
        let row = HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: S(13))).foregroundStyle(color)
            Text(tag).font(Brand.label(9)).tracking(0.8).foregroundStyle(color).fixedSize()
            Text(text).font(.system(size: S(12.5), weight: .semibold)).foregroundStyle(Brand.ink).fixedSize()
            Text(detail).font(.system(size: S(11.5))).foregroundStyle(Brand.mute).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            if let open {
                Text(open.wrappedValue ? "Hide" : "Show").font(.system(size: S(11.5))).foregroundStyle(Brand.mute)
                Image(systemName: open.wrappedValue ? "chevron.up" : "chevron.down").font(.system(size: S(9.5), weight: .semibold)).foregroundStyle(Brand.mute)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.28)))
        .contentShape(Rectangle())
        if let open { Button { open.wrappedValue.toggle() } label: { row }.buttonStyle(SteerButton()).help(detail) } else { row.help(detail) }
    }
}

/// Test hook `--background --ship-ok-demo <test id> <session ref>` (scratch project selected): a dry idle session on the ref
/// that built the test (its request or key result), then "OK · ship it" on the card: logs who hears it and the line sent.
enum ShipOKDemo {
    static func log(_ s: String) { FileHandle.standardError.write(("[ship-ok] " + s + "\n").data(using: .utf8)!) }
    @MainActor static func run(_ m: AppModel, test: String, session: String) {
        guard CommandLine.arguments.contains("--background"), let p = m.project, let ref = ItemRef(ref: session),
              let s = m.start(projectId: p.id, item: ref, intent: .build, dry: true) else { log("no session"); return }
        s.status = .idle
        m.evaluateNudges()     // sets the baseline before the OK
        let b = m.board(for: p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            guard let t = b.ships.first(where: { $0.id == test }) else { log("no test"); return }
            log("ready to ship: \(b.testPhase(t)?.readyToShip == true) · session covers test: \(s.covers("test:" + test)) · hears it: \(m.liveSession(for: "test:" + test, in: p) === s)")
            m.authoriseShip(t, in: p)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                m.evaluateNudges()
                log("during the grace: \(m.nudges.map { "\($0.ref) [\($0.queuedNote ?? "\($0.kind)")]" })")
                m.rushNudges.insert(p.id); m.evaluateNudges()
                log("pinged: \(m.recentPings.map { "\($0.ref) \($0.intent.rawValue)" }) · covers test now: \(s.covers("test:" + test))")
                log("line: \(m.shipHint("test:" + test, intent: .release, in: p) ?? "none")")
                NSApp.terminate(nil)
            }
        }
    }
}
