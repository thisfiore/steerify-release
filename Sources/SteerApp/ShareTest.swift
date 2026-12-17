import AppKit
import SwiftUI

// MARK: - Shared test (request r261210-112222; choices share-test-page "A", share-test-result "use")
//
// Share on a To test card → the relay (relay/review.mjs, type "test") keeps a copy of the card's stage / prod tests
// (label, link, check, picture) and gives a link anyone can open: they type a name and mark each test works / not
// right with a note. Their answers come back under each test; "Use <name>'s answer" turns one into your verdict
// (per-test OK / To refine with their notes), so nothing moves until you click. Same reviews.json as shared choices,
// key "test:<item id>". A re-delivery sends the new version to the same link; older answers say which version.

extension ChoiceReviews {
    static func testKey(_ item: ShipItem) -> String { "test:" + item.id }

    /// The tests a teammate can try: a web link off this Mac (stage / prod). Local, app and picture-only tests stay out.
    static func shareableTests(_ item: ShipItem, boardDir: String) -> [(index: Int, test: ShipTest, url: String)] {
        let envs = TestEnvs.load(boardDir)
        return item.tests.enumerated().compactMap { i, t in
            guard let u = t.url else { return nil }
            let raw = TestEnvs.boardFile(u, board: boardDir) ?? u
            return TestWhere.of(raw, item: item, envs: envs) == .prod ? (i, t, raw) : nil
        }
    }

    static func testBody(_ item: ShipItem, project p: Project, channel: String?) -> [String: Any] {
        let tests: [[String: Any]] = shareableTests(item, boardDir: p.boardDir).map { i, t, url in
            var x: [String: Any] = ["n": i, "label": t.label, "url": url, "check": t.check ?? ""]
            if let rel = t.img, let img = picture(rel.hasPrefix("/") ? rel : (p.boardDir as NSString).appendingPathComponent(rel)) {
                x["img"] = ["type": img.1, "data": img.0.base64EncodedString()]
            }
            return x
        }
        var b: [String: Any] = ["type": "test", "project": p.name, "title": item.title, "what": BoardText.plain(item.what),
                                "version": item.version, "tests": tests]
        if let channel { b["channel"] = channel }
        return b
    }
}

@MainActor
extension AppModel {
    /// Share the card (or send its new version to the same link) and copy the link.
    func shareTest(_ item: ShipItem, in p: Project, done: ((String?) -> Void)? = nil) {
        let R = ChoiceReviews.shared, key = ChoiceReviews.testKey(item)
        guard AppModel.mayWriteBoards || CommandLine.arguments.contains("--share-test"), let base = ChoiceReviews.base(p) else { done?(nil); return }
        R.busy.insert(key)
        Task {
            let (link, why) = await shareTestNow(item, in: p, base: base)
            R.busy.remove(key)
            if let link {
                if !CommandLine.arguments.contains("--background") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string)
                    _ = SteerifyMCP.call("notify", ["message": "Test link copied: a teammate marks each test and comments", "ref": key], board: p.boardDir)
                }
            } else {
                FileHandle.standardError.write("[share-test] failed: \(why)\n".data(using: .utf8)!)
                if !CommandLine.arguments.contains("--background") {
                    _ = SteerifyMCP.call("notify", ["message": "Could not share the test: " + why], board: p.boardDir)
                }
            }
            done?(link)
        }
    }

    /// PUT to the open link (same link, answers kept) or POST a new one. Returns the link, or why there is none.
    @discardableResult
    func shareTestNow(_ item: ShipItem, in p: Project, base: URL) async -> (link: String?, why: String) {
        let R = ChoiceReviews.shared, key = ChoiceReviews.testKey(item)
        let old = R.share(p.boardDir, key)
        let body = ChoiceReviews.testBody(item, project: p, channel: RelayConfig.of(p)?.channel)
        guard !((body["tests"] as? [Any])?.isEmpty ?? true) else { return (nil, "it has no stage / prod test to try online") }
        if let old, old.open, let (code, o) = await ChoiceReviews.call("PUT", base.appendingPathComponent("v1/review/\(old.id)"), secret: old.secret, json: body), code == 200 {
            var s = old; s.rev = o["rev"] as? Int ?? old.rev + 1; s.version = item.version
            R.write(p.boardDir, key, s); return (old.url, "")
        }
        let r = await ChoiceReviews.call("POST", base.appendingPathComponent("v1/review"), json: body)
        if let (code, o) = r, code == 200, let id = o["id"] as? String, let sec = o["secret"] as? String, let url = o["url"] as? String {
            R.write(p.boardDir, key, ChoiceShare(id: id, secret: sec, url: url, at: AppModel.iso.string(from: Date()), open: true, rev: 1,
                                                 answers: old?.answers ?? [], seen: old?.seen ?? 0, version: item.version))
            return (url, "")
        }
        return (nil, ChoiceReviews.failure(r, test: true))
    }

    func stopSharingTest(_ item: ShipItem, in p: Project) {
        let R = ChoiceReviews.shared, key = ChoiceReviews.testKey(item)
        guard var s = R.share(p.boardDir, key), let base = ChoiceReviews.base(p) else { return }
        s.open = false
        R.write(p.boardDir, key, s)
        Task { _ = await ChoiceReviews.call("DELETE", base.appendingPathComponent("v1/review/\(s.id)"), secret: s.secret) }
    }

    func markTestAnswersSeen(_ item: ShipItem, in p: Project) {
        let R = ChoiceReviews.shared, key = ChoiceReviews.testKey(item)
        guard var s = R.share(p.boardDir, key), s.seen != s.answers.count else { return }
        s.seen = s.answers.count
        R.write(p.boardDir, key, s)
    }

    /// Test hook: `--share-test <item id>` (+ STEERIFY_RELAY_URL at a local relay): share it, print the link, fetch the
    /// answers every 3 s for `--share-review-secs` seconds (default 20), print them; with `--use-first`, use the first
    /// answer on the current version as your verdict and print the verdict.
    func shareTestTestHook() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--share-test"), i + 1 < a.count else { return }
        let id = a[i + 1]
        let secs = a.firstIndex(of: "--share-review-secs").flatMap { $0 + 1 < a.count ? Double(a[$0 + 1]) : nil } ?? 20
        let log = { (s: String) in FileHandle.standardError.write("[share-test] \(s)\n".data(using: .utf8)!) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let p = self.project, let item = self.board(for: p).ships.first(where: { $0.id == id }) else { log("no item \(id)"); return }
            log("shareable \(ChoiceReviews.shareableTests(item, boardDir: p.boardDir).map { $0.index + 1 })")
            self.shareTest(item, in: p) { link in
                log("link \(link ?? "none")")
                let end = Date().addingTimeInterval(secs)
                @MainActor func tick() {
                    self.syncReviews(force: true) {
                        let s = ChoiceReviews.shared.share(p.boardDir, ChoiceReviews.testKey(item))
                        log("answers \(s?.answers.count ?? 0): " + (s?.answers.map { "\($0.name) v\($0.v) " + $0.marks.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.ok ? "ok" : "no")" }.joined(separator: ",") }.joined(separator: " | ") ?? ""))
                        if Date() < end { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { tick() }; return }
                        if a.contains("--use-first"), let b = Optional(self.board(for: p)), let cur = b.ships.first(where: { $0.id == id }),
                           let first = s?.answers.first(where: { $0.v == cur.version && !$0.marks.isEmpty }) {
                            b.useTeammate(first, on: cur)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {   // the save is async: read the file back
                                let d = (BoardFiles.json(p.boardDir, "decisions.json") as? [String: Any])?["choices"] as? [String: Any]
                                let v = d?["ship:" + id] as? [String: Any] ?? [:]
                                let t = (v["tests"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { k, x -> String in
                                    let x = x as? [String: Any] ?? [:]
                                    return "\((Int(k) ?? 0) + 1)=\(x["ok"] as? Bool == true ? "ok" : x["note"] as? String ?? "refine")"
                                }
                                log("verdict \(v["pick"] as? String ?? "none") note \(v["note"] as? String ?? "") tests \(t)")
                                exit(0)
                            }
                            return
                        }
                        exit(0)
                    }
                }
                tick()
            }
        }
    }
}

extension BoardStore {
    /// "Use <name>'s answer" (choice share-test-result "use"): their marks become your per-test answers, their notes
    /// your notes ("Giulia: …"), and the verdict follows: any test not right → Refine; every shared test works → OK.
    func useTeammate(_ a: ReviewAnswer, on item: ShipItem) {
        var tests: [Int: [String: Any]] = [:], anyBad = false
        for (k, m) in a.marks {
            guard let i = Int(k), item.tests.indices.contains(i) else { continue }
            if m.ok { tests[i] = ["ok": true] }
            else { anyBad = true; tests[i] = m.note.isEmpty ? ["refine": true] : ["note": "\(a.name): \(m.note)", "refine": true] }
        }
        let shared = ChoiceReviews.shareableTests(item, boardDir: project.boardDir).map(\.index)
        let allOK = !shared.isEmpty && shared.allSatisfy { a.marks[String($0)]?.ok == true }
        let line = a.note.isEmpty ? "Tested by \(a.name) (shared link)" : "\(a.name): \(a.note)"
        let cur = shipNote(item)
        setShipAnswer(item, tests: tests, pick: anyBad ? "refine" : allOK ? "ok" : nil,
                      note: cur.contains(line) ? nil : cur.isEmpty ? line : cur + "\n" + line)
    }
}

// MARK: - On the To test card

/// Under the card's header: Share with a teammate, or once shared the link, answers, Copy / Stop, and Use <name>'s answer.
struct ShareTestBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var R = ChoiceReviews.shared
    @ObservedObject var board: BoardStore
    let item: ShipItem
    @State private var copied = false
    @State private var menu = false

    var body: some View {
        let p = board.project
        let key = ChoiceReviews.testKey(item)
        let shareable = ChoiceReviews.shareableTests(item, boardDir: p.boardDir)
        let s = R.share(p.boardDir, key)
        if !shareable.isEmpty || s != nil {
            let busy = R.busy.contains(key)
            let current = (s?.answers ?? []).filter { $0.v == item.version }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button { if let s, s.open { menu.toggle() } else { share() } } label: {
                        HStack(spacing: 5) {
                            if busy { ProgressView().controlSize(.mini) } else { Image(systemName: s?.open == true ? "link" : "person.2.wave.2").font(.system(size: S(10.5), weight: .semibold)) }
                            Text(copied ? "Link copied" : s?.open == true ? "Shared · \(s!.answers.count) answer\(s!.answers.count == 1 ? "" : "s")" : "Share with a teammate")
                                .font(.system(size: S(11), weight: .semibold))
                            if let s, s.open, s.answers.count > s.seen {
                                Text("\(s.answers.count - s.seen) NEW").font(Brand.label(8)).tracking(0.6).padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Capsule().fill(Brand.amber)).foregroundStyle(Color(hex: 0x1a1200))
                            }
                        }
                        .foregroundStyle(s?.open == true ? Brand.blue : Brand.mute)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().stroke(s?.open == true ? Brand.blue.opacity(0.5) : Brand.line2))
                    }
                    .buttonStyle(.plain).pointerStyle(.link).disabled(busy || (s?.open != true && shareable.isEmpty))
                    .help(s?.open == true ? "A teammate opens the link, tries each test and marks it. Their answer is advice until you use it."
                          : "Copy a link a teammate opens: \(shareable.count) stage / prod test\(shareable.count == 1 ? "" : "s"), marked works / not right with notes. No account.")
                    .popover(isPresented: $menu, arrowEdge: .bottom) { panel(s).padding(12) }
                    if s?.open != true, shareable.count < item.tests.count, !shareable.isEmpty {
                        Text("\(shareable.count) of \(item.tests.count) tests online").font(.system(size: S(10.5))).foregroundStyle(Brand.mute)
                            .help("Only tests with a stage / prod link go on the shared page")
                    }
                    if let s, !s.open { Text("link off").font(.system(size: S(10.5))).foregroundStyle(Brand.mute) }
                    Spacer(minLength: 0)
                }
                // One line per teammate on this version: their tally, then Use their answer.
                ForEach(current) { a in
                    let ok = a.marks.values.filter(\.ok).count, bad = a.marks.count - ok
                    HStack(spacing: 8) {
                        Text(a.name).font(.system(size: S(12), weight: .semibold)).foregroundStyle(Brand.cream)
                        if ok > 0 { Text("✓ \(ok)").font(.system(size: S(11.5), weight: .bold, design: .monospaced)).foregroundStyle(Brand.green) }
                        if bad > 0 { Text("✕ \(bad)").font(.system(size: S(11.5), weight: .bold, design: .monospaced)).foregroundStyle(Brand.red) }
                        if !a.note.isEmpty {
                            Text("“\(a.note)”").font(.system(size: S(11.5))).italic().foregroundStyle(Brand.ink.opacity(0.8)).lineLimit(2).help(a.note)
                        }
                        Spacer(minLength: 0)
                        Button { board.useTeammate(a, on: item) } label: {
                            Label("Use \(a.name)'s answer", systemImage: "arrow.down.to.line").font(.system(size: S(11), weight: .semibold))
                        }
                        .buttonStyle(SteerButton()).foregroundStyle(Brand.blue)
                        .help("Their marks become your test answers and their notes your notes. Nothing moves until you click.")
                    }
                }
                let older = (s?.answers ?? []).count - current.count
                if older > 0 {
                    Text("\(older) answer\(older == 1 ? "" : "s") on an earlier version").font(.system(size: S(10.5))).foregroundStyle(Brand.mute)
                }
            }
            .padding(.horizontal, s?.answers.isEmpty == false ? 10 : 0).padding(.vertical, s?.answers.isEmpty == false ? 8 : 0)
            .background(RoundedRectangle(cornerRadius: 10).fill(s?.answers.isEmpty == false ? Brand.blue.opacity(0.07) : .clear))
            .onAppear { if s?.answers.isEmpty == false { model.markTestAnswersSeen(item, in: p) } }
        }
    }

    private func share() {
        model.shareTest(item, in: board.project) { link in
            guard link != nil else { return }
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        }
    }

    @ViewBuilder private func panel(_ s: ChoiceShare?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SHARED TEST").font(Brand.label(8.5)).tracking(0.8).foregroundStyle(Brand.blue)
            if let s {
                Text(s.url).font(.system(size: S(11.5), design: .monospaced)).foregroundStyle(Brand.cream).textSelection(.enabled).lineLimit(1)
                Text("Anyone with the link types a name and marks each test. You decide: Use their answer, or give your own.")
                    .font(.system(size: S(11))).foregroundStyle(Brand.mute).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Copy link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.url, forType: .string); menu = false }
                    Button("Open") { if let u = URL(string: s.url) { NSWorkspace.shared.open(u) }; menu = false }
                    Spacer()
                    Button("Stop sharing") { model.stopSharingTest(item, in: board.project); menu = false }.foregroundStyle(Brand.red)
                }.buttonStyle(SteerButton()).font(.system(size: S(11.5)))
            }
        }.frame(width: S(380), alignment: .leading)
    }
}

/// Under one test: what each teammate marked on it (this version), with their note.
struct TeammateMarks: View {
    @ObservedObject private var R = ChoiceReviews.shared
    let board: BoardStore
    let item: ShipItem
    let index: Int

    var body: some View {
        let marks = (R.share(board.project.boardDir, ChoiceReviews.testKey(item))?.answers ?? [])
            .filter { $0.v == item.version }.compactMap { a in a.marks[String(index)].map { (a.name, $0) } }
        if !marks.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(m.1.ok ? "✓" : "✕").font(.system(size: S(11.5), weight: .bold)).foregroundStyle(m.1.ok ? Brand.green : Brand.red)
                        Text(m.0).font(.system(size: S(11.5), weight: .semibold)).foregroundStyle(Brand.cream)
                        Text(m.1.note.isEmpty ? (m.1.ok ? "works" : "not right") : "“\(m.1.note)”")
                            .font(.system(size: S(11.5))).foregroundStyle(Brand.ink.opacity(0.8)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Brand.blue.opacity(0.08)))
        }
    }
}
