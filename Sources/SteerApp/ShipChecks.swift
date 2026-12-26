import SwiftUI
import Combine

// MARK: - Checks before a release, on the Test Mac (deck test-mac-standard, page test-mac-release, pick A)
//
// Ship runs the product's "before-release" parts of the test plan first, on exactly what would go out. All pass: it ships.
// One fails: it stops, and you fix it with Claude or ship anyway. When the Test Mac can't take them, the Claude session
// that ships runs them itself on this Mac, in the background. Once a release is out, its "release" parts test the copy
// people get. Nothing here polls: it follows the jobs of TestMac.

@MainActor
final class ShipChecks: ObservableObject {
    static let shared = ShipChecks()
    enum Outcome: Equatable { case running, passed, failed, here }
    struct Check: Equatable, Identifiable {
        var id: String { part.id }
        let part: TestPlanPart
        var job: String?
        var state: Outcome = .running
        var why: String?
    }
    struct Gate: Equatable {
        let key: String, projectId: String, product: String
        var checks: [Check]
        var state: Outcome { ShipChecks.sum(checks.map(\.state)) }
        var passed: [String] { checks.filter { $0.state == .passed }.map(\.part.id) }
    }
    @Published private(set) var gates: [String: Gate] = [:]
    private var onward: [String: (Outcome) -> Void] = [:]
    /// Tests of a released copy: what to say when one ends.
    private var after: [String: (TestJob) -> Void] = [:]
    private var follow: AnyCancellable?

    /// One that can't run there sends them all here; else it waits for the last one, then one failure is enough.
    nonisolated static func sum(_ s: [Outcome]) -> Outcome {
        s.contains(.here) ? .here : s.contains(.running) ? .running : s.contains(.failed) ? .failed : .passed
    }
    /// A job as a check: every step fine, or why not.
    nonisolated static func read(_ j: TestJob) -> (Outcome, String?) {
        switch j.state {
        case .waiting, .running: return (.running, nil)
        case .here: return (.here, nil)
        case .done where j.passed == j.steps.count: return (.passed, nil)
        case .done:
            let bad = TestJob.result(in: j.out)?.steps.first { !$0.ok }
            return (.failed, bad.map { [$0.text, $0.note].compactMap { $0 }.joined(separator: ": ") } ?? "\(j.passed ?? 0) of \(j.steps.count) steps fine")
        case .failed, .stopped: return (.failed, j.note)
        }
    }

    /// Sends the parts; `then` hears once: passed, failed (the gate stays, for the sheet) or here.
    func start(key: String, project p: Project, product: String, parts: [TestPlanPart], productRepo: String?, then: @escaping (Outcome) -> Void) {
        guard gates[key] == nil else { return }
        gates[key] = Gate(key: key, projectId: p.id, product: product, checks: parts.map { Check(part: $0) })
        onward[key] = then
        listen()
        send(parts, p, product: product, productRepo: productRepo, title: { $0.name + " · before the release" }, extra: nil) { [weak self] sent in
            guard let self, self.gates[key] != nil else { return sent.forEach { if case .success(let j) = $0.1 { TestMac.shared.stop(j.id) } } }
            for (id, r) in sent {
                guard let i = self.gates[key]?.checks.firstIndex(where: { $0.part.id == id }) else { continue }
                switch r {
                case .success(var j):           // a check before a release waits for the Test Mac: no countdown, never here
                    j.hold = true; self.gates[key]?.checks[i].job = j.id; TestMac.shared.add(j)
                case .failure(let f): self.gates[key]?.checks[i].state = .failed; self.gates[key]?.checks[i].why = f.why
                }
            }
            self.look()
        }
    }

    /// Cancel, Ship anyway, or on to Claude: what still runs there is stopped.
    func drop(_ key: String) {
        guard let g = gates.removeValue(forKey: key) else { return }
        onward[key] = nil
        for c in g.checks where c.state == .running { if let j = c.job { TestMac.shared.stop(j) } }
    }

    /// The release is out: the copy people get is installed, updated… there. Waits for the Test Mac if it is off, no countdown.
    func released(_ parts: [TestPlanPart], project p: Project, product: String, productRepo: String?, version: String, before: String, ended: @escaping (TestJob) -> Void) {
        guard !parts.isEmpty, TestMac.shared.peer != nil else { return }
        listen()
        send(parts, p, product: product, productRepo: productRepo, title: { $0.name + " · " + version }, extra: "The version just released: \(version) (the one before: \(before)). Test the released copy, not a build of this folder.") { [weak self] sent in
            for case (_, .success(var j)) in sent {
                j.hold = !TestMac.shared.available
                self?.after[j.id] = ended
                TestMac.shared.add(j)
            }
        }
    }

    private func send(_ parts: [TestPlanPart], _ p: Project, product: String, productRepo: String?, title: @escaping (TestPlanPart) -> String, extra: String?,
                      then: @escaping ([(String, Result<TestJob, TestingBranch.Failure>)]) -> Void) {
        let titles = parts.map { String(title($0).prefix(80)) }
        Task {
            let out = await Task.detached(priority: .userInitiated) { () -> [(String, Result<TestJob, TestingBranch.Failure>)] in
                var built: [String: Result<(TestingBranch.Built, String), TestingBranch.Failure>] = [:]      // one push per repo
                return zip(parts, titles).map { part, title in
                    guard let repo = (part.repo ?? productRepo).flatMap({ p.resolveRepo($0) }) ?? p.repos.first, repo.exists else { return (part.id, .failure(.init(why: "its repo is not on this Mac"))) }
                    let b = built[repo.path] ?? {
                        do {
                            let t = TestingBranch(repo: repo.path, base: p.release?.repos[repo.name]?.branch ?? "main")
                            guard let origin = t.origin(), TestingBranch.safe(origin) else { return .failure(.init(why: "\(repo.name) has no origin the Test Mac can clone")) }
                            let b = try t.release(BoardFiles.slug(product)); try t.push(b)
                            return .success((b, origin))
                        } catch { return .failure(error as? TestingBranch.Failure ?? .init(why: error.localizedDescription)) }
                    }()
                    built[repo.path] = b
                    return (part.id, b.map { b, origin in
                        var j = TestJob(id: UUID().uuidString, projectId: p.id, item: nil, session: "", title: title, steps: part.steps ?? [], how: [part.how, extra].compactMap { $0 }.joined(separator: "\n"),
                                        film: part.film ?? false, repo: repo.name, origin: origin, branch: b.branch, commit: b.commit, features: b.features)
                        j.part = part.id; j.told = true          // no session asked: the ship sheet and the plan show it
                        return j
                    })
                }
            }.value
            then(out)
        }
    }

    private func listen() {
        guard follow == nil else { return }
        follow = TestMac.shared.$jobs.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }
    private func look() {
        let jobs = TestMac.shared.jobs
        for (key, g) in gates {
            var n = g
            for i in n.checks.indices where n.checks[i].state == .running {
                guard let j = jobs.first(where: { $0.id == n.checks[i].job }) else { continue }
                (n.checks[i].state, n.checks[i].why) = Self.read(j)
            }
            if n != g { gates[key] = n }
            if n.state != .running, let then = onward.removeValue(forKey: key) { then(n.state) }
        }
        for (id, say) in after { if let j = jobs.first(where: { $0.id == id }), !j.open { after[id] = nil; say(j) } }
    }

    /// Test copies only: a gate as it looks, without a Test Mac (`--ship-checks-demo running|failed`).
    func demo(_ what: String, key: String, project: String, product: String) {
        func part(_ id: String, _ n: String) -> TestPlanPart { TestPlanPart(id: id, name: n, how: "", place: .testmac, when: .beforeRelease) }
        func job(_ id: String) -> String? { TestMac.shared.jobs.last { $0.part == id }?.id }
        gates[key] = Gate(key: key, projectId: project, product: product, checks: [
            Check(part: part("app", "Mac app"), job: job("app"), state: .passed),
            Check(part: part("speed", "Speed"), job: job("speed"), state: what == "failed" ? .failed : .running, why: what == "failed" ? "To test: scroll: 41 ms, limit 36" : nil)])
    }
}

extension AppModel {
    /// Ship, from the sheet: the checks first, when the product has any (true = they run, the sheet stays open).
    func shipWithChecks(_ pr: ReleaseProduct, in p: Project, from: ProductState, items: [ShipItem], skipped: [ShipItem], note: String) -> Bool {
        let parts = TestPlan.load(p.boardDir)?.parts(.beforeRelease, product: pr.id, repo: pr.repo) ?? []
        let there = parts.filter { $0.place == .testmac }, key = p.id + "/" + pr.id
        let ship = { [weak self] (checks: [TestPlanPart], checked: [String]) in
            _ = self?.shipProduct(pr, in: p, from: from, items: items, skipped: skipped, note: note, checks: checks, checked: checked)
        }
        // Nothing to run there: the release script, or the session, runs its own.
        guard !there.isEmpty else { ship([], []); return false }
        // What ships is on the release branch already, and the Test Mac is there: Steerify runs them. Else whoever ships
        // still has to change or merge code first, or there is no Test Mac: that session runs them.
        let asIs = WorkFlow.of(p) == .main && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && items.allSatisfy { notesHint("test:" + $0.id, in: p) == nil }
        // Off or busy, the checks wait for it there (they never fall back to this Mac).
        guard asIs, TestMac.shared.role == .desk, TestMac.shared.peer != nil else { ship(parts, []); return false }
        ShipChecks.shared.start(key: key, project: p, product: pr.id, parts: there, productRepo: pr.repo) { [weak self] end in
            let ok = ShipChecks.shared.gates[key]?.passed ?? []
            switch end {
            case .running: break
            case .passed, .here:
                ShipChecks.shared.drop(key)
                if ShipRuns.shared.ask?.productId == pr.id { ShipRuns.shared.ask = nil }
                ship(end == .here ? parts.filter { !ok.contains($0.id) } : [], ok)
            case .failed:       // the sheet says it; if you closed it, it comes back unless you are in another one
                if ShipRuns.shared.ask == nil { ShipRuns.shared.ask = ShipAsk(projectId: p.id, productId: pr.id) }
                self?.showToast("\(pr.name) did not ship: a check failed", projectId: p.id)
            }
        }
        return true
    }

    /// For the session that ships: the checks it runs first.
    static func checksBrief(_ parts: [TestPlanPart], mac: Bool) -> String {
        "\n\nBEFORE anything goes out, run these checks of the project's test plan on exactly what will ship"
            + (mac ? ", with test_on_mac and their part (the result is typed into this session; on a flow with branches: after merging, before deploying)" : "")
            + ". A part placed on the Test Mac runs only there: if it is off or busy, it waits; never run it on this Mac yourself. No Test Mac connected → ask_choice whether to run it here (then STEERIFY_CHECKS_HERE=1, in the background: invisible, never a window in front or focused). Then start the release command with STEERIFY_CHECKED=<the parts that passed there>.\n"
            + parts.map { "- part \($0.id) (\($0.name)): \(($0.steps ?? []).joined(separator: "; ")). How: \($0.how)" }.joined(separator: "\n")
            + "\nOne fails → ship nothing: fix it and check again, or ask with ask_choice whether to ship anyway."
    }

    /// "Fix with Claude" on a failed check.
    func fixCheck(_ g: ShipChecks.Gate, product pr: ReleaseProduct) {
        var x = ItemRef(ref: "release:" + g.projectId)!; x.title = "Release: " + pr.name
        let bad = g.checks.filter { $0.state == .failed }.map { c in
            "- \(c.part.name) (part \(c.part.id)): \(c.why ?? "failed")" + (c.job.flatMap(TestJob.load).map { ". Pictures and result.json: \($0.out.path)" } ?? "")
        }.joined(separator: "\n")
        ShipChecks.shared.drop(g.key); ShipRuns.shared.ask = nil
        start(projectId: g.projectId, item: x, intent: .fix, extraBrief: "\(pr.name) did not ship: a check before the release failed.\n\(bad)\n\nFind the cause and fix it (never the limit or the check, unless it is wrong: then say why), "
            + "run that part again with test_on_mac, commit and push. Don't ship: say it is ready, the user presses Ship again.", fresh: true)
    }

    /// A product landed: test the copy people get.
    func checkReleased(_ r: ShipRun, version: String, in p: Project) {
        let parts = (TestPlan.load(p.boardDir)?.parts(.release, product: r.product.id, repo: r.product.repo) ?? []).filter { $0.place == .testmac }
        ShipChecks.shared.released(parts, project: p, product: r.product.id, productRepo: r.product.repo, version: version, before: r.from.version) { [weak self] j in
            let (end, why) = ShipChecks.read(j)
            guard end != .passed, j.state != .stopped else { return }
            if end == .here {
                var x = ItemRef(ref: "release:" + p.id)!; x.title = j.title
                self?.start(projectId: p.id, item: x, intent: .look, extraBrief: TestMac.message(j, mac: TestMac.shared.peer?.name ?? "The Test Mac") + "\nHow: \(j.how ?? "")", fresh: true)
            } else { self?.showToast("\(j.title): \(why ?? "failed")", projectId: p.id, seconds: 20) }
        }
    }
}

// MARK: - In the ship sheet

struct ShipChecksBox: View {
    let gate: ShipChecks.Gate
    @ObservedObject private var t = TestMac.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer").font(.system(size: S(11))).foregroundStyle(Brand.green)
                Text(t.peer?.name ?? "Test Mac").font(.system(size: S(12), weight: .semibold)).foregroundStyle(Brand.ink)
                Text("checks before the release").font(.system(size: S(11.5))).foregroundStyle(Brand.mute)
            }
            ForEach(gate.checks) { c in
                let j = t.jobs.first { $0.id == c.job }
                Rectangle().fill(Brand.line).frame(height: 1)
                HStack(spacing: 10) {
                    ZStack {
                        Brand.panel2
                        if let j, let i = t.thumbs[j.id] { Image(nsImage: i).resizable().scaledToFill() } else { PixelIcon(name: "test", size: 14).foregroundStyle(Brand.mute) }
                    }
                    .frame(width: S(64), height: S(40)).clipShape(RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).stroke(Brand.line2))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.part.name).font(.system(size: S(12.5), weight: .medium)).foregroundStyle(Brand.ink)
                        if let w = c.why { Text(w).font(.system(size: S(11))).foregroundStyle(Brand.mute).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                        else if let j, j.state == .running { JobSteps(job: j) }
                    }
                    Spacer(minLength: 6)
                    Text(word(c, j)).font(.system(size: S(11.5), weight: .semibold)).foregroundStyle(c.state == .passed ? Brand.green : c.state == .failed ? Brand.red : Brand.blue)
                }
            }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Brand.bg)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.line))
    }
    private func word(_ c: ShipChecks.Check, _ j: TestJob?) -> String {
        switch c.state {
        case .passed: return "passed"
        case .failed: return "failed"
        case .here: return "runs here"
        case .running: return j?.state == .running ? "testing" : j == nil && c.job == nil ? "sending" : "next"
        }
    }
}

extension TestPlan {
    /// You picked the Mac: Claude keeps it when it rewrites the plan.
    static func move(_ part: String, _ to: TestPlanPart.Place, in project: Project) {
        guard var plan = load(project.boardDir), let i = plan.parts.firstIndex(where: { $0.id == part }) else { return }
        plan.parts[i].place = to; plan.parts[i].byUser = true
        ProjectStore.setManifestKey(project, "testPlan", plan.json)
    }
}

// MARK: - Release tab: how this project is tested (page test-mac-place, pick A)

struct TestPlanCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var t = TestMac.shared
    let project: Project
    @State private var edits = 0                 // a Mac was switched: read the plan again
    private static let standard = StandardLibrary.all().first { $0.id == "test-mac" }     // read once, not at every redraw

    var body: some View {
        let _ = edits
        let plan = TurnMemo.get("testplan:\(edits):" + project.id) { TestPlan.load(project.boardDir) }
        let standard = Self.standard
        if plan != nil || (t.peer != nil && t.role == .desk && standard != nil) {
            Card {
                HStack {
                    Text("HOW IT IS TESTED").font(Brand.label(9)).tracking(0.8).foregroundStyle(Brand.amber)
                    Spacer()
                    if let standard {
                        ClaudeButton(title: plan == nil ? "Set up with Claude" : "Check with Claude") { model.installStandard(standard, in: project) }
                            .help(plan == nil ? "Claude finds what to test in \(project.name), how and when, and tries it once on \(mac)" : "Claude compares the plan with the code and fixes what is out of date")
                    }
                }
                if let plan { ForEach(plan.parts) { row($0) } } else {
                    Text("No test plan yet: every session works out by itself what to test on \(mac), and how.").font(.system(size: S(12))).foregroundStyle(Brand.mute)
                }
            }
        }
    }
    private var mac: String { t.peer?.name ?? "the Test Mac" }

    private func row(_ p: TestPlanPart) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Brand.line).frame(height: 1).padding(.bottom, 9)
            HStack(alignment: .center, spacing: 12) {
                Text(p.name).font(.system(size: S(12.5), weight: .semibold)).foregroundStyle(.white).frame(width: S(120), alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    if let w = p.what { Text(w).font(.system(size: S(11.5))).foregroundStyle(Brand.mute).lineLimit(1) }
                    Text(p.how.replacingOccurrences(of: "\n", with: " · ")).font(.system(size: S(11), design: .monospaced)).foregroundStyle(Brand.cream).lineLimit(1).help(p.how)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(p.when == .feature ? "every feature" : p.when == .beforeRelease ? "before a release" : "every release")
                        .font(.system(size: S(11))).foregroundStyle(p.when == .feature ? Brand.mute : Brand.amber)
                    if let l = last(p) { Text(l.0).font(.system(size: S(10.5))).foregroundStyle(l.1) }
                }.fixedSize()
                place(p)
            }
            if let n = p.needs, !n.isEmpty, p.place == .testmac {
                Text("Needs there: " + n.joined(separator: ", ")).font(.system(size: S(10.5))).foregroundStyle(Brand.mute).lineLimit(2).padding(.top, 4).padding(.leading, S(120) + 12)
            }
        }
    }
    private func last(_ p: TestPlanPart) -> (String, Color)? {
        guard let j = t.jobs.last(where: { $0.projectId == project.id && $0.part == p.id && $0.state != .here && $0.state != .stopped }) else { return nil }
        if j.open { return (j.state == .running ? "testing now" : "waits", Brand.blue) }
        let day = j.ended.map { " " + ReleaseProducts.day(Date(timeIntervalSince1970: $0)) } ?? ""
        return j.state == .done && j.passed == j.steps.count ? ("passed" + day, Brand.green) : ("failed" + day, Brand.red)
    }

    /// Which Mac (design system: Mac switch).
    private func place(_ p: TestPlanPart) -> some View {
        HStack(spacing: 0) {
            side(t.peer?.name ?? "Test Mac", on: p.place == .testmac, fill: Brand.green, ink: Brand.bg) { put(p, .testmac) }
            side("This Mac", on: p.place == .here, fill: Brand.panel2, ink: Brand.ink) { put(p, .here) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.line2)).fixedSize()
    }
    private func side(_ name: String, on: Bool, fill: Color, ink: Color, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            Text(name).font(.system(size: S(11), weight: on ? .semibold : .regular)).foregroundStyle(on ? ink : Brand.mute)
                .lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5).background(on ? fill : .clear).contentShape(Rectangle())
        }
        .buttonStyle(SteerButton()).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func put(_ p: TestPlanPart, _ to: TestPlanPart.Place) {
        if p.place != to { TestPlan.move(p.id, to, in: project); edits += 1 }
    }
}
