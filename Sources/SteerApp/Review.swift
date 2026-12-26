import AppKit
import SwiftUI

// MARK: - Shared choice review (request r261203-173929; choices share-review-access "link", share-review-result "advice")
//
// Share on a choice → the relay (relay/review.mjs) keeps a copy (title, why, labels, points, one picture per option)
// and gives a link anyone can open: they type a name, pick an option, leave a note. No account.
// Their answers come back here as advice: votes under each option, notes on the card, and in Claude's brief.
// The pick stays yours. reviews.json in the board folder: {"<choice id>": {id, secret, url, at, open, rev, answers, checked}}.
// It travels with the board (GitHub), so the phone sees the answers too; the secret is as private as the relay channel.

struct ReviewAnswer: Identifiable, Hashable {
    let id: String
    let name: String
    let pick: String      // option id, "" = only a note
    let note: String
    let at: String
    /// A shared test (key "test:<id>"): per test (index in the card's tests, as text) works / not right + note.
    var marks: [String: ReviewMark] = [:]
    /// The card version the teammate tested (shared tests).
    var v: Int = 1

    static func parse(_ a: [String: Any]) -> ReviewAnswer? {
        guard let id = a["id"] as? String, let name = a["name"] as? String else { return nil }
        var marks: [String: ReviewMark] = [:]
        for (k, m) in a["marks"] as? [String: Any] ?? [:] {
            if let m = m as? [String: Any], let ok = m["ok"] as? Bool { marks[k] = ReviewMark(ok: ok, note: m["note"] as? String ?? "") }
        }
        return ReviewAnswer(id: id, name: name, pick: a["pick"] as? String ?? "", note: a["note"] as? String ?? "", at: a["at"] as? String ?? "",
                            marks: marks, v: a["v"] as? Int ?? 1)
    }
    var json: [String: Any] {
        var o: [String: Any] = ["id": id, "name": name, "pick": pick, "note": note, "at": at]
        if !marks.isEmpty { o["marks"] = marks.mapValues { ["ok": $0.ok, "note": $0.note] }; o["v"] = v }
        return o
    }
}

struct ReviewMark: Hashable { let ok: Bool; let note: String }

struct ChoiceShare: Hashable {
    let id: String
    let secret: String
    let url: String
    let at: String
    var open: Bool
    var rev: Int
    var answers: [ReviewAnswer]
    var seen: Int          // answers you have looked at (the card says "N new")
    /// A shared test: the card version on the link (a re-delivery sends the new one to the same link).
    var version: Int = 1
}

@MainActor
final class ChoiceReviews: ObservableObject {
    static let shared = ChoiceReviews()
    @Published private(set) var version = 0
    @Published var busy: Set<String> = []           // choice ids being shared / refreshed
    private var cache: [String: (mtime: Date, shares: [String: ChoiceShare])] = [:]
    var syncing = false
    var lastSync: [String: Date] = [:]

    static func file(_ dir: String) -> String { (dir as NSString).appendingPathComponent("reviews.json") }

    func shares(_ dir: String) -> [String: ChoiceShare] {
        let f = Self.file(dir)
        let m = (try? FileManager.default.attributesOfItem(atPath: f)[.modificationDate] as? Date) ?? .distantPast
        if let c = cache[dir], c.mtime == m { return c.shares }
        var out: [String: ChoiceShare] = [:]
        if let d = FileManager.default.contents(atPath: f), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            for (k, v) in o {
                guard let s = v as? [String: Any], let id = s["id"] as? String, let sec = s["secret"] as? String, let url = s["url"] as? String else { continue }
                let answers = (s["answers"] as? [[String: Any]] ?? []).compactMap(ReviewAnswer.parse)
                out[k] = ChoiceShare(id: id, secret: sec, url: url, at: s["at"] as? String ?? "", open: s["open"] as? Bool ?? true,
                                     rev: s["rev"] as? Int ?? 1, answers: answers, seen: s["seen"] as? Int ?? 0, version: s["version"] as? Int ?? 1)
            }
        }
        cache[dir] = (m, out)
        return out
    }

    func share(_ dir: String, _ choice: String) -> ChoiceShare? { shares(dir)[choice] }

    func write(_ dir: String, _ choice: String, _ s: ChoiceShare?) {
        let f = Self.file(dir)
        var o = (FileManager.default.contents(atPath: f).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        if let s {
            var e: [String: Any] = ["id": s.id, "secret": s.secret, "url": s.url, "at": s.at, "open": s.open, "rev": s.rev, "seen": s.seen,
                                    "answers": s.answers.map(\.json)]
            if choice.hasPrefix("test:") { e["version"] = s.version }
            o[choice] = e
        } else { o[choice] = nil }
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: URL(fileURLWithPath: f), options: .atomic) }
        cache[dir] = nil
        version += 1
    }

    /// The share body: the choice as the reviewer sees it, one picture per option (shot or the drawn mockup).
    static func body(_ d: BoardDecision, project p: Project, channel: String?) -> [String: Any] {
        let opts: [[String: Any]] = d.options.map { o in
            var x: [String: Any] = ["id": o.id, "letter": DecisionCard.letter(o, in: d), "label": DecisionCard.name(o), "points": o.points, "rec": o.rec]
            if let rel = o.shot ?? MockSnapshots.shared.picture(for: o, boardDir: p.boardDir), let img = picture(rel.hasPrefix("/") ? rel : (p.boardDir as NSString).appendingPathComponent(rel)) {
                x["img"] = ["type": img.1, "data": img.0.base64EncodedString()]
            }
            return x
        }
        var b: [String: Any] = ["project": p.name, "title": d.title, "why": d.why, "options": opts]
        if let channel { b["channel"] = channel }
        return b
    }

    /// A picture under the relay's 3 MB per option: as it is, or re-encoded as JPEG at most 2400 px wide.
    static func picture(_ path: String) -> (Data, String)? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let ext = (path as NSString).pathExtension.lowercased()
        if data.count <= 2_800_000, ["png", "jpg", "jpeg", "webp", "gif"].contains(ext) {
            return (data, ext == "jpg" || ext == "jpeg" ? "image/jpeg" : "image/" + ext)
        }
        guard let img = NSImage(data: data), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, 2400 / Double(cg.width))
        let w = Int(Double(cg.width) * scale), h = Int(Double(cg.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        guard let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]), jpg.count <= 3_000_000 else { return nil }
        return (jpg, "image/jpeg")
    }

    static func base(_ p: Project) -> URL? {
        if let c = RelayConfig.of(p) { return c.url }
        return URL(string: ProcessInfo.processInfo.environment["STEERIFY_RELAY_URL"] ?? "https://relay.steerify.dev")
    }

    /// Why a share failed, for the toast (request r261210-154711): no answer at all, an old relay that does not know
    /// shared tests yet (it reads them as a choice with no options), or the relay's own refusal.
    static func failure(_ r: (Int, [String: Any])?, test: Bool = false) -> String {
        guard let (code, o) = r else { return "the relay did not answer (offline, or the relay is down)" }
        let e = (o["error"] as? String) ?? "HTTP \(code)"
        if test, e.contains("2 options") { return "the relay is out of date (it does not know this kind of link yet)" }
        return "the relay refused it (\(e))"
    }

    static func call(_ method: String, _ url: URL, secret: String? = nil, json: Any? = nil) async -> (Int, [String: Any])? {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = 60
        if let secret { r.setValue("Bearer " + secret, forHTTPHeaderField: "authorization") }
        if let json { r.setValue("application/json", forHTTPHeaderField: "content-type"); r.httpBody = try? JSONSerialization.data(withJSONObject: json) }
        guard let (d, resp) = try? await URLSession.shared.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode else { return nil }
        return (code, (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:])
    }
}

@MainActor
extension AppModel {
    /// Share (or re-share after a revision: same link) and copy the link.
    func shareChoice(_ d: BoardDecision, in p: Project, quiet: Bool = false, done: ((String?) -> Void)? = nil) {
        let R = ChoiceReviews.shared
        guard AppModel.mayWriteBoards || CommandLine.arguments.contains("--share-review"), let base = ChoiceReviews.base(p) else { done?(nil); return }
        R.busy.insert(d.id)
        let old = R.share(p.boardDir, d.id)
        Task {
            // Mockups and prototypes are drawn into pictures in the background: wait for them (up to 10 s), so the
            // reviewer sees every option, not a letter.
            for _ in 0..<20 {
                let missing = d.options.contains { $0.shot == nil && ($0.mockHTML != nil || $0.proto != nil) && MockSnapshots.shared.picture(for: $0, boardDir: p.boardDir) == nil }
                if !missing { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            let body = ChoiceReviews.body(d, project: p, channel: RelayConfig.of(p)?.channel)
            var link: String? = nil, last: (Int, [String: Any])? = nil
            if let old, old.open, let (code, o) = await ChoiceReviews.call("PUT", base.appendingPathComponent("v1/review/\(old.id)"), secret: old.secret, json: body), code == 200 {
                var s = old; s.rev = o["rev"] as? Int ?? old.rev + 1
                R.write(p.boardDir, d.id, s); link = old.url
            } else {
                last = await ChoiceReviews.call("POST", base.appendingPathComponent("v1/review"), json: body)
                if let (code, o) = last, code == 200, let id = o["id"] as? String, let sec = o["secret"] as? String, let url = o["url"] as? String {
                    let s = ChoiceShare(id: id, secret: sec, url: url, at: AppModel.iso.string(from: Date()), open: true, rev: 1, answers: old?.answers ?? [], seen: old?.seen ?? 0)
                    R.write(p.boardDir, d.id, s); link = url
                }
            }
            R.busy.remove(d.id)
            if let link {
                if !quiet, !CommandLine.arguments.contains("--background") {   // test copies (and a phone's share) leave your clipboard alone
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string)
                    _ = SteerifyMCP.call("notify", ["message": "Review link copied: anyone with it can pick and comment", "ref": "choice:" + d.id], board: p.boardDir)
                }
            } else if !CommandLine.arguments.contains("--background") {
                _ = SteerifyMCP.call("notify", ["message": "Could not share the choice: " + ChoiceReviews.failure(last)], board: p.boardDir)
            }
            done?(link)
        }
    }

    func stopSharing(_ d: BoardDecision, in p: Project) {
        let R = ChoiceReviews.shared
        guard var s = R.share(p.boardDir, d.id), let base = ChoiceReviews.base(p) else { return }
        s.open = false
        R.write(p.boardDir, d.id, s)
        Task { _ = await ChoiceReviews.call("DELETE", base.appendingPathComponent("v1/review/\(s.id)"), secret: s.secret) }
    }

    func markReviewsSeen(_ d: BoardDecision, in p: Project) {
        let R = ChoiceReviews.shared
        guard var s = R.share(p.boardDir, d.id), s.seen != s.answers.count else { return }
        s.seen = s.answers.count
        R.write(p.boardDir, d.id, s)
    }

    /// Fetch the answers of every open share (on the relay's "pull", when the app comes forward, every 10 min).
    func syncReviews(force: Bool = false, done: (() -> Void)? = nil) {
        let R = ChoiceReviews.shared
        guard !R.syncing, AppModel.mayWriteBoards || CommandLine.arguments.contains("--share-review") || CommandLine.arguments.contains("--share-test") || CommandLine.arguments.contains("--share-deck") else { done?(); return }
        let due = projects.filter { p in force || (R.lastSync[p.id].map { Date().timeIntervalSince($0) > 60 } ?? true) }
            .map { p in (p, R.shares(p.boardDir).filter { $0.value.open }) }.filter { !$0.1.isEmpty }
        guard !due.isEmpty else { done?(); return }
        R.syncing = true
        Task {
            for (p, shares) in due {
                R.lastSync[p.id] = Date()
                guard let base = ChoiceReviews.base(p) else { continue }
                var fresh = 0
                // A shared test re-delivered since: send the new version to the same link (older answers stay, marked).
                for (key, s) in shares where key.hasPrefix("test:") {
                    if let item = board(for: p).ships.first(where: { "test:" + $0.id == key }), item.version > s.version {
                        await shareTestNow(item, in: p, base: base)
                    }
                }
                for (choice, s) in R.shares(p.boardDir).filter({ $0.value.open }) {
                    guard let (code, o) = await ChoiceReviews.call("GET", base.appendingPathComponent("v1/review/\(s.id)/answers"), secret: s.secret) else { continue }
                    if code == 404 { var x = s; x.open = false; R.write(p.boardDir, choice, x); continue }
                    guard code == 200 else { continue }
                    let answers = (o["answers"] as? [[String: Any]] ?? []).compactMap(ReviewAnswer.parse)
                    guard answers != s.answers || (o["open"] as? Bool ?? true) != s.open else { continue }
                    fresh += answers.filter { a in !s.answers.contains(a) }.count
                    var x = s; x.answers = answers; x.open = o["open"] as? Bool ?? true
                    R.write(p.boardDir, choice, x)
                }
                if fresh > 0 {
                    board(for: p).reload()
                    if !CommandLine.arguments.contains("--background") {
                        _ = SteerifyMCP.call("notify", ["message": fresh == 1 ? "A teammate answered a shared link" : "\(fresh) new answers on shared links"], board: p.boardDir)
                    } else { FileHandle.standardError.write("[reviews] \(p.id): \(fresh) new\n".data(using: .utf8)!) }
                }
            }
            R.syncing = false
            done?()
        }
    }
}

// MARK: - On the choice card

/// "Share for review" (copies the link) or, once shared: the link, the answer count, Copy / Stop.
struct ShareReviewButton: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var R = ChoiceReviews.shared
    let d: BoardDecision
    let project: Project
    @State private var copied = false
    @State private var menu = false

    var body: some View {
        let s = R.share(project.boardDir, d.id)
        let busy = R.busy.contains(d.id)
        Button {
            if let s, s.open { menu.toggle() } else { share() }
        } label: {
            HStack(spacing: 5) {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: s?.open == true ? "link" : "person.2.wave.2").font(.system(size: S(10.5), weight: .semibold)) }
                Text(copied ? "Link copied" : s?.open == true ? "Shared · \(s!.answers.count) answer\(s!.answers.count == 1 ? "" : "s")" : "Share for review")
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
        .buttonStyle(.plain).pointerStyle(.link).disabled(busy)
        .help(s?.open == true ? "Anyone with the link can pick an option and leave a note. Their answers are advice: you still choose."
                              : "Copy a link anyone can open: they type a name, pick an option and leave a note. No account.")
        .popover(isPresented: $menu, arrowEdge: .bottom) { panel(s).padding(12) }
    }

    private func share() {
        model.shareChoice(d, in: project) { link in
            guard link != nil else { return }
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        }
    }

    @ViewBuilder private func panel(_ s: ChoiceShare?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SHARED FOR REVIEW").font(Brand.label(8.5)).tracking(0.8).foregroundStyle(Brand.blue)
            if let s {
                Text(s.url).font(.system(size: S(11.5), design: .monospaced)).foregroundStyle(Brand.cream).textSelection(.enabled).lineLimit(1)
                Text("Anyone with the link types a name, picks and comments. You still choose.").font(.system(size: S(11))).foregroundStyle(Brand.mute)
                HStack(spacing: 8) {
                    Button("Copy link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.url, forType: .string); menu = false }
                    Button("Open") { if let u = URL(string: s.url) { NSWorkspace.shared.open(u) }; menu = false }
                    Button("Update it") { menu = false; share() }.help("Send the choice as it is now (after a revision): same link, answers kept")
                    Spacer()
                    Button("Stop sharing") { model.stopSharing(d, in: project); menu = false }.foregroundStyle(Brand.red)
                }.buttonStyle(SteerButton()).font(.system(size: S(11.5)))
            }
        }.frame(width: S(380), alignment: .leading)
    }
}

/// Reviewers' answers under the options: who picked what, and their notes (advice; the pick stays yours).
struct ReviewAnswersStrip: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var R = ChoiceReviews.shared
    let d: BoardDecision
    let project: Project

    var body: some View {
        if let s = R.share(project.boardDir, d.id), !s.answers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("REVIEWERS · \(s.answers.count)").font(Brand.label(9)).tracking(0.8).foregroundStyle(Brand.blue)
                    // Votes per option, most first: "A ×2 · B ×1".
                    let votes = d.options.map { o in (o, s.answers.filter { $0.pick == o.id }) }.filter { !$0.1.isEmpty }.sorted { $0.1.count > $1.1.count }
                    ForEach(votes, id: \.0.id) { o, a in
                        Text("\(DecisionCard.letter(o, in: d)) ×\(a.count)").font(.system(size: S(11), weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Brand.blue.opacity(0.18))).foregroundStyle(Brand.cream)
                            .help(a.map(\.name).joined(separator: ", "))
                    }
                    Spacer()
                    if !s.open { Text("link off").font(.system(size: S(10.5))).foregroundStyle(Brand.mute) }
                    Text("Advice: you choose").font(.system(size: S(10.5))).foregroundStyle(Brand.mute)
                }
                ForEach(s.answers) { a in
                    let o = d.options.first { $0.id == a.pick }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(a.name).font(.system(size: S(12), weight: .semibold)).foregroundStyle(Brand.cream)
                        Text(o.map { DecisionCard.letter($0, in: d) + " · " + DecisionCard.name($0) } ?? "no pick")
                            .font(.system(size: S(11.5))).foregroundStyle(o == nil ? Brand.mute : Brand.blue).lineLimit(1)
                        if !a.note.isEmpty {
                            Text("“\(a.note)”").font(.system(size: S(11.5))).italic().foregroundStyle(Brand.ink.opacity(0.8)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Brand.blue.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.blue.opacity(0.3)))
            .onAppear { model.markReviewsSeen(d, in: project) }
        }
    }
}

@MainActor
extension AppModel {
    /// Test hook: `--share-review <choice id>` (+ STEERIFY_RELAY_URL at a local relay): share it, print the link,
    /// then fetch the answers every 3 s and print the count, for `--share-review-secs` seconds (default 20); quit.
    func shareReviewTestHook() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--share-review"), i + 1 < a.count else { return }
        let id = a[i + 1]
        let secs = a.firstIndex(of: "--share-review-secs").flatMap { $0 + 1 < a.count ? Double(a[$0 + 1]) : nil } ?? 20
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let p = self.project, let d = self.board(for: p).decisions.first(where: { $0.id == id }) else {
                FileHandle.standardError.write("[reviews] no choice \(id)\n".data(using: .utf8)!); return
            }
            self.shareChoice(d, in: p) { link in
                FileHandle.standardError.write("[reviews] link \(link ?? "none")\n".data(using: .utf8)!)
                let end = Date().addingTimeInterval(secs)
                @MainActor func tick() {
                    self.syncReviews(force: true) {
                        let n = ChoiceReviews.shared.share(p.boardDir, d.id)?.answers.count ?? 0
                        FileHandle.standardError.write("[reviews] answers \(n)\n".data(using: .utf8)!)
                        if Date() < end { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { tick() } }
                    }
                }
                tick()
            }
        }
    }
}
