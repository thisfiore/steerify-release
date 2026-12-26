import Foundation
import SwiftUI
import CoreServices

// MARK: - Models (read loosely: current and older board formats both decode)

struct BoardOption: Identifiable, Hashable {
    let id: String
    let label: String
    let rec: Bool
    let points: [String]
    let mockHTML: String?      // inline HTML mockup
    let shot: String?          // image path relative to the board folder
    let proto: String?         // HTML prototype path relative to the board folder
    var simple = false         // small diagram (board class "mock simple")
    var scheme = false         // drawn from a logic scheme spec (board.json `scheme`), not a UI mockup
    /// The part of the option's picture the decision is about (0–1, from the top-left): zoomed on the card, framed live.
    var focus: CGRect? = nil
    var focusLabel = ""
}

struct BoardDecision: Identifiable, Hashable {
    let id: String
    let title: String
    let why: String            // may contain HTML
    let areas: [String]
    let tags: [String]
    let added: String?
    let revisedAt: String?
    let multi: Bool
    let gallery: [(img: String, caption: String, proto: String?)]
    let options: [BoardOption]
    /// When Claude marked the choice built (board.json `built`, ISO date).
    var built: String? = nil
    /// Where the choice came from ("request:<id>", "road:<slug>", …): board.json `from` (stamped by ask_choice),
    /// else a request id named in its why ("From request r261119-095609"). Choices of one origin are one piece of work.
    var origin: String? = nil
    /// The deck this choice is a page of (board.json `deck`, written by ask_deck), and its topic there.
    var deck: String? = nil
    var topic = ""
    /// Hash of the item's whole JSON: any edit (title, text, options…) makes the card redraw.
    var stamp: Int = 0
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.stamp == b.stamp }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(stamp) }
}

/// A decision deck (chapter Decision decks): several choices of one feature as one presentation. Its pages are
/// ordinary choices (`BoardDecision.deck`), grouped in topics; you pick inside it and send the whole set once.
struct BoardDeck: Identifiable, Hashable {
    let id: String
    let title: String
    let why: String
    let added: String?
    let revisedAt: String?
    var origin: String? = nil
    /// Topics in order, each with its page ids (choice ids) in order.
    var topics: [Topic] = []
    struct Topic: Hashable { let name: String; let pages: [String] }
    var pageIds: [String] { topics.flatMap(\.pages) }
}

extension BoardStore {
    func deck(_ id: String) -> BoardDeck? { decks.first { $0.id == id } }
    /// A deck's pages, in order (a page missing from the board is skipped).
    func pages(of d: BoardDeck) -> [BoardDecision] { d.pageIds.compactMap { id in decisions.first { $0.id == id } } }
    /// When you sent the deck to Claude (Review → Send): decisions.json `choices["deck:<id>"] = {pick: "sent", at}`.
    /// A revision of the deck after that reopens it.
    func deckSent(_ d: BoardDeck) -> String? {
        let v = verdict("deck:" + d.id)
        guard v.pickString == "sent", let at = v.at else { return nil }
        if let r = d.revisedAt, at < r { return nil }
        return at
    }
    /// A page of a deck you have not sent yet: its pick is saved, but no session hears about it (requirement DD-4).
    func heldInDeck(_ d: BoardDecision) -> Bool {
        guard let id = d.deck, let deck = deck(id) else { return false }
        return deckSent(deck) == nil
    }
}

extension BoardDecision {
    static func origin(from: String?, why: String) -> String? {
        if let f = from?.trimmingCharacters(in: .whitespaces), !f.isEmpty {
            return f.contains(":") ? f : "request:" + f
        }
        guard let m = why.range(of: #"\br\d{6}-\d{6}\b"#, options: .regularExpression) else { return nil }
        return "request:" + why[m]
    }
}

extension BoardStore {
    /// The origin an item is grouped by: a choice's origin, a request itself, a delivery's built choice's origin.
    func originKey(of ref: String) -> String? {
        if ref.hasPrefix("request:") { return ref }
        if ref.hasPrefix("choice:") { return decisions.first { "choice:" + $0.id == ref }?.origin }
        if ref.hasPrefix("test:"), let s = ships.first(where: { "test:" + $0.id == ref }) {
            return s.choices.lazy.compactMap { c in self.decisions.first { $0.id == c }?.origin }.first
        }
        return nil
    }
}

struct ShipTest: Hashable { let label: String; let url: String?; let check: String?; let img: String?; var run: TestRun? = nil
    /// A prod test (`when: "prod"`): only testable once the feature is live (chapter The core loop: two tests per feature).
    var prod = false }   // run: an automated test run (`result`), drawn instead of a picture

struct ShipItem: Identifiable, Hashable {
    let id: String
    let title: String
    let area: String
    let status: String         // local | needs-deploy | live
    let what: String
    let tested: [String]
    let howTo: [String]
    let tests: [ShipTest]
    let issues: [String]
    let shots: [(img: String, caption: String)]
    var repos: [String] = []
    /// Roadmap items this delivery belongs to (exact text or slug), from the item's "road" field.
    var roads: [String] = []
    /// Choices this delivery built (ids, from the item's "choices" field).
    var choices: [String] = []
    /// Requirements this delivery meets (ids, from the item's "reqs" field): your OK marks them built.
    var reqs: [String] = []
    /// Feature crops: image path → the part of the picture to show in the list (0–1 rect, from `focus` on a test or shot).
    var focus: [String: CGRect] = [:]
    /// What kind of test this is (request r261121-235412): a design to approve, a test on your Mac, or one on stage / prod.
    var kind: TestKind = .local
    /// The delivery said its kind (not guessed from the links).
    var kindSaid = false
    /// What Claude did with each note of the previous version (same order as get_item's user_notes), for the recap.
    var notesDone: [String] = []
    /// Why this version exists (versions 2+, from the delivery's "why"): shown next to the version, counted by the weekly review.
    var why = ""
    static let whyNames = ["note": "your note", "bug": "bug found", "scope": "more added", "live": "released"]
    let version: Int
    let updated: String?
    var stamp: Int = 0
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.version == b.version && a.stamp == b.stamp }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(version); h.combine(stamp) }
}

/// Where a To test item is tested, and so what your OK does (request r261121-235412).
enum TestKind: String {
    case design, local, online
    /// `kind` from the delivery ("design" | "local" | "stage" | "prod"), else guessed from the test links:
    /// a prototype → design; a real host (not localhost) → stage / prod; anything else → on your Mac.
    static func of(_ raw: String?, urls: [String]) -> TestKind {
        switch raw?.lowercased() {
        case "design", "mockup", "proto": return .design
        case "local", "mac": return .local
        case "stage", "staging", "prod", "production", "live", "online": return .online
        default: break
        }
        if urls.contains(where: { $0.contains("protos/") }) { return .design }
        let online = urls.contains { u in
            guard let url = URL(string: u), let sch = url.scheme, sch.hasPrefix("http"), let h = url.host else { return false }
            return !(h == "localhost" || h == "127.0.0.1" || h.hasSuffix(".local"))
        }
        return online ? .online : .local
    }
    var label: String { switch self { case .design: "design"; case .local: "on your Mac"; case .online: "on stage / prod" } }
    var icon: String { switch self { case .design: "paintpalette"; case .local: "laptopcomputer"; case .online: "globe" } }
    var color: Color { switch self { case .design: Brand.cream; case .local: Brand.blue; case .online: Brand.amber } }
    /// What the OK does, one line on the card.
    var okDoes: String {
        switch self {
        case .design: "OK approves the look · Claude builds it, nothing to release"
        case .local: "OK sends it to the release"
        case .online: "Already out there · OK closes it"
        }
    }
    /// The card can only be tested once it is released.
    static let waitsLine = "Testable after the release · it goes out with the next one, then comes back here"
}

extension ShipItem {
    /// Tested on stage / prod and not out yet: the delivery said stage / prod, or its status is needs-deploy.
    var waitsForRelease: Bool { kind == .online && status != "live" && (kindSaid || status == "needs-deploy") }
    /// Nothing to ship: an approved design is built, not released.
    var releases: Bool { kind != .design }
    /// The card header: 2–4 short bullets. `what` as lines ("- a\n- b") or a list; older prose → its sentences (max 3).
    var bullets: [String] {
        let plain = BoardText.plain(what)
        let lines = plain.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).drop { "-•*·–".contains($0) }.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if lines.count > 1 { return Array(lines.prefix(5)) }
        var out: [String] = []
        plain.enumerateSubstrings(in: plain.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { out.append(s) }
        }
        return Array((out.isEmpty ? [plain] : out).prefix(3))
    }
}

struct Requirement: Identifiable, Hashable {
    let id: String; let text: String; let status: String; let src: String?; let area: String; let group: String
    /// Why it is settled (board.json `evidence`): "OK on To test · …", "chapter approved …", a file or commit.
    var evidence: String? = nil
}
struct RoadItem: Identifiable, Hashable {
    var id: String { BoardFiles.slug(text) }; let text: String; let status: String; let track: String; let area: String
    /// Optional third element of a track item: {req, for, at, doneAt, area} (requests filed by Steerify).
    var request: String? = nil
    var forChapter: String? = nil
    var doneAt: String? = nil
    /// Last status change (meta.moved, ISO), else when it was done or filed: the chapter's activity (chapter-order).
    var movedAt: String? = nil
    /// What the key result is for: "core" (the objective is met when every core item is done) or an extra:
    /// "test", "tutorial", "enhancement", "later". Set by Claude or by you (meta.kind); nil = guessed from the words.
    var kindTag: String? = nil
    /// The kind was proposed by Claude and waits for your Keep / Undo on the chapter.
    var kindProposed: Bool = false

    static let kinds = ["core", "test", "tutorial", "enhancement", "later"]
    /// The kind in use: the tag, else a guess from the text (a "Later: …" idea, a tutorial, a test project…).
    var kind: String { kindTag ?? Self.guessKind(text) }
    var isCore: Bool { kind == "core" }
    var kindGuessed: Bool { kindTag == nil }

    static func guessKind(_ text: String) -> String {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("later") || t.hasPrefix("someday") || t.hasPrefix("maybe") || t.hasPrefix("nice to have") || t.hasPrefix("idea:") { return "later" }
        if t.hasPrefix("tutorial") || t.hasPrefix("video") || t.hasPrefix("docs:") || t.hasPrefix("launch pass") { return "tutorial" }
        if t.hasPrefix("test ") || t.hasPrefix("tests") || t.hasPrefix("test:") || t.hasPrefix("usability study") || t.hasPrefix("e2e") { return "test" }
        if t.hasPrefix("polish") || t.hasPrefix("enhancement") || t.hasPrefix("refine") { return "enhancement" }
        return "core"
    }
}

/// OKR reading of a chapter: the core decides whether the objective is met; extras never hold it back.
struct ChapterProgress {
    let core: [RoadItem], extras: [RoadItem]
    var coreDone: Int { core.filter { $0.status == "done" }.count }
    var extrasDone: Int { extras.filter { $0.status == "done" }.count }
    /// Extras that are still promised work (later ideas are not).
    var extrasOpen: Int { extras.filter { $0.status != "done" && $0.kind != "later" }.count }
    var fraction: Double { core.isEmpty ? 0 : Double(coreDone) / Double(core.count) }
    var coreReleased: Bool { !core.isEmpty && coreDone == core.count }
    /// The day the last core key result was marked done (when known).
    var releasedOn: String? { coreReleased ? core.compactMap(\.doneAt).max() : nil }
    init(_ items: [RoadItem]) {
        let c = items.filter(\.isCore)
        // A chapter with no core at all (only extras): every item counts, as before.
        if c.isEmpty { core = items; extras = [] } else { core = c; extras = items.filter { !$0.isCore } }
    }
}
/// A roadmap chapter (track). `draft`: drafted by Claude from a feature request, waiting for your OK.
struct Chapter: Identifiable, Hashable { var id: String { name }; let name: String; let area: String; let draft: Bool; let request: String?; let objective: String? }

/// A user verdict / pick as stored in decisions.json → choices[key].
struct Verdict { var pick: Any?; var note: String; var at: String?; var v: Int?; var parked: Bool
    var pickString: String? { pick as? String }
}

// MARK: - Store

/// One project's board, read from its workspace folder and kept live with FSEvents (no polling).
@MainActor
final class BoardStore: ObservableObject {
    let project: Project
    @Published private(set) var decisions: [BoardDecision] = [] { didSet { memo = [:] } }
    @Published private(set) var decks: [BoardDeck] = [] { didSet { memo = [:] } }
    @Published private(set) var ships: [ShipItem] = [] { didSet { memo = [:] } }
    @Published private(set) var requirements: [Requirement] = [] { didSet { memo = [:] } }
    @Published private(set) var roadmap: [RoadItem] = [] { didSet { memo = [:] } }
    @Published private(set) var chapters: [Chapter] = []
    /// Chapters in focus (board.json `focus`, up to 3, in order; request r261123-095911): first on the Roadmap,
    /// a ★ Focus filter on the tabs.
    @Published private(set) var focus: [String] = [] { didSet { memo = [:] } }
    @Published private(set) var areas: [(key: String, name: String)] = []
    @Published private(set) var goal: String = ""
    @Published private(set) var store: [String: Any] = ["choices": [String: Any](), "history": [Any]()] {
        didSet { choiceMap = (store["choices"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }; memo = [:] }
    }
    /// Verdicts as native dictionaries, converted once per change. Reading them straight from `store`
    /// re-bridged the whole decisions file on every lookup (the hot spot of 19 Nov).
    private(set) var choiceMap: [String: [String: Any]] = [:]
    @Published private(set) var loadedAt = Date.distantPast { didSet { memo = [:] } }
    /// Answers that are costly to work out and only change with the board (an item's thread, a session's stage).
    /// Emptied on every board change, and after 5 s for what lives outside the board files (the request log).
    private var memo: [String: Any] = [:] { didSet { if memo.isEmpty { volatileMemo = [:] } } }
    private var volatileMemo: [String: Any] = [:]
    private var memoAt = Date.distantPast
    /// `durable`: the answer depends only on the board files (and what the key names), so it stays until the board
    /// changes. Otherwise it also expires after 5 s. Durable rows keep scrolling the roadmap cheap (21 Nov: the 5 s
    /// expiry recomputed every row's thread and pictures while scrolling).
    func memoized<T>(_ key: String, durable: Bool = false, _ make: () -> T) -> T {
        if durable {
            if let hit = memo[key] { return hit as! T }
            let v = make(); memo[key] = v as Any; return v
        }
        if Date().timeIntervalSince(memoAt) > 5 { volatileMemo = [:]; memoAt = Date() }
        if let hit = volatileMemo[key] { return hit as! T }
        let v = make(); volatileMemo[key] = v as Any; return v
    }
    @Published private(set) var links: [SessionLink] = [] { didSet { memo = [:] } }
    /// Local AI: roadmap proposals read from recent commits (LocalAI.swift), never applied by themselves.
    @Published var commitProposals: [RoadProposal] = [] { didSet { memo = [:] } }
    /// Local AI: key results a recent Claude session is working on (LocalAI.swift), never applied by themselves.
    @Published var sessionProposals: [RoadProposal] = [] { didSet { memo = [:] } }
    var commitCheckedAt = Date.distantPast
    private var manifestTime: Date?

    private var stream: FSEventStreamRef?

    init(project: Project) {
        self.project = project
        reload()
        watch()
    }

    // MARK: Reading

    static let debug = ProcessInfo.processInfo.environment["STEERIFY_DEBUG"] != nil

    /// Size + modification date of each board file as last read: a reload re-reads only the files that changed
    /// (a session start writes sessions.json; it no longer re-parses the 1 MB of board, To test and choices).
    private var sigs: [String: FileSig] = [:]
    /// Bumped when a board-folder file other than the four parsed here changes (requests, tasks, starts, labels,
    /// areas, deploys, inbox): views that read those from disk redraw, the board's own answers stay cached.
    @Published private(set) var sideAt = Date.distantPast { didSet { volatileMemo = [:] } }

    private func changed(_ name: String) -> Bool {
        let s = FileSig(path: (project.boardDir as NSString).appendingPathComponent(name))
        defer { sigs[name] = s }
        return sigs[name] != s
    }

    /// Re-read what changed on disk. `announce: false` stays quiet when no board file changed (FSEvents for files
    /// that are not the board); callers that just wrote something themselves keep the default and always refresh.
    @discardableResult
    func reload(announce: Bool = true) -> Bool {
        let dir = project.boardDir, t0 = Date()
        let first = loadedAt == .distantPast
        let boardChanged = changed("board.json"), shipsChanged = changed("delivered.json")
        let storeChanged = changed("decisions.json"), linksChanged = changed("sessions.json")
        if boardChanged || shipsChanged { readBoard(dir, boardChanged: boardChanged, shipsChanged: shipsChanged) }
        if storeChanged {
            // Unreadable (git conflict markers, half-written): keep the answers on screen, never show "nothing answered".
            if let raw = BoardFiles.json(dir, "decisions.json") as? [String: Any] ?? (BoardFiles.unreadable(dir, "decisions.json") ? nil : [:]) {
                store = raw["choices"] != nil ? raw : ["choices": [String: Any](), "history": [Any]()]
            }
        }
        if linksChanged { links = SessionLinks.load(dir) }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: project.manifest)[.modificationDate] as? Date) ?? nil
        if !first, mtime != manifestTime {
            let id = project.id
            DispatchQueue.main.async { NotificationCenter.default.post(name: .steerifyManifestChanged, object: id) }
        }
        manifestTime = mtime
        let any = boardChanged || shipsChanged || storeChanged
        if Self.debug { FileHandle.standardError.write("reload \(project.id) board=\(boardChanged) ships=\(shipsChanged) choices=\(storeChanged) sessions=\(linksChanged) \(Int(Date().timeIntervalSince(t0) * 1000)) ms\n".data(using: .utf8)!) }
        if any || first { loadedAt = Date() }
        else if announce && !linksChanged { sideAt = Date() }   // a caller wrote a side file (requests, tasks…)
        // Announce real reloads only (not the first load inside init), and never synchronously:
        // listeners may ask the model for this very board.
        if !first, any || linksChanged || announce {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .steerifyBoardReloaded, object: nil) }
        }
        return any || linksChanged
    }

    /// ⌘R: read every board file again, changed or not.
    func reread() { sigs = [:]; reload() }

    /// FSEvents: what changed in the board folder. Pictures, prototypes, perf numbers and backups change nothing
    /// the app shows from the board; a side file only redraws what reads it.
    fileprivate func filesChanged(_ paths: [String]?) {
        let rel = paths.map { ps in ps.compactMap { BoardStore.relevant($0, in: project.boardDir) } }
        if let rel, rel.isEmpty { return }
        if rel.map({ $0.contains { BoardStore.parsed.contains($0) || $0 == "steerify.json" } }) ?? true {
            if reload(announce: false) { return }
        }
        sideAt = Date()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .steerifyBoardReloaded, object: nil) }
    }

    static let parsed: Set<String> = ["board.json", "delivered.json", "decisions.json", "sessions.json"]
    /// The board-relative path of a changed file, or nil when nothing reads it on a change.
    nonisolated static func relevant(_ path: String, in dir: String) -> String? {
        let base = (dir as NSString).standardizingPath + "/"
        var r = (path as NSString).standardizingPath + (path.hasSuffix("/") ? "/" : "")
        if r.hasPrefix(base) { r = String(r.dropFirst(base.count)) }
        else if r + "/" == base { return "." }               // the folder itself (moved, rescanned)
        else if let i = r.range(of: "/.steerify/") { r = String(r[i.upperBound...]) }   // /private/var vs /var
        let top = r.split(separator: "/").first.map(String.init) ?? r
        if ["img", "protos", "kit", "briefs", ".git"].contains(top) { return nil }
        if top == "mockups" && !r.hasSuffix("/mockup.json") { return nil }   // a mockup's screens: only its manifest counts
        let name = (r as NSString).lastPathComponent
        if name.hasPrefix(".") || name.hasSuffix(".prev.json") || name.hasSuffix(".tmp") || name.contains(".sb-") || name.hasSuffix("~") { return nil }
        if ["perf.jsonl", "deliver.mjs", "README.md"].contains(name) { return nil }
        return r
    }

    private func readBoard(_ dir: String, boardChanged: Bool, shipsChanged: Bool) {
        if boardChanged { readBoardFile(dir) }
        if shipsChanged { readShips(dir) }
        var areaList = boardAreas
        // Older boards have no areas map: derive them from what the items use.
        if areaList.isEmpty {
            let used = Set(ships.map(\.area) + decisions.flatMap(\.areas) + roadmap.map(\.area)).filter { !$0.isEmpty }
            areaList = used.sorted().map { ($0, $0.capitalized) }
        }
        let next = areaList.sorted { $0.1 < $1.1 }.map { (key: $0.0, name: $0.1) }
        if next.map(\.key) != areas.map(\.key) || next.map(\.name) != areas.map(\.name) { areas = next }
    }

    private var boardAreas: [(String, String)] = []

    private func readBoardFile(_ dir: String) {
        // Unreadable (git conflict markers, half-written): keep the last good board on screen, never an empty one.
        guard let board = BoardFiles.json(dir, "board.json") as? [String: Any] ?? (BoardFiles.unreadable(dir, "board.json") ? nil : [:]) else { return }
        goal = board["goal"] as? String ?? ""

        var areaList: [(String, String)] = []
        if let a = board["areas"] as? [String: Any] {
            for (k, v) in a { areaList.append((k, (v as? [String: Any])?["name"] as? String ?? k)) }
        }
        boardAreas = areaList

        decisions = (board["decisions"] as? [[String: Any]] ?? []).map { d in
            let opts = (d["options"] as? [[String: Any]] ?? []).map { o in
                BoardOption(id: str(o["id"]), label: str(o["label"]), rec: o["rec"] as? Bool ?? false,
                            points: o["points"] as? [String] ?? [], mockHTML: o["mock"] as? String,
                            shot: o["shot"] as? String, proto: o["proto"] as? String,
                            simple: (o["simple"] as? Bool ?? false) || (d["simple"] as? Bool ?? false),
                            scheme: o["scheme"] is [String: Any],
                            focus: (o["focus"] as? [Any]).flatMap { a -> CGRect? in
                                let r = a.compactMap { ($0 as? NSNumber)?.doubleValue }
                                return r.count == 4 && r[2] > 0 && r[3] > 0 ? CGRect(x: r[0], y: r[1], width: r[2], height: r[3]) : nil },
                            focusLabel: o["focusLabel"] as? String ?? "")
            }
            let gal = (d["gallery"] as? [[String: Any]] ?? []).compactMap { g -> (String, String, String?)? in
                guard let img = g["img"] as? String else { return nil }
                return (img, str(g["caption"]), g["proto"] as? String)
            }
            var bd = BoardDecision(id: str(d["id"]), title: str(d["title"]), why: str(d["why"] ?? d["meta"]),
                                 areas: d["areas"] as? [String] ?? [], tags: d["tags"] as? [String] ?? [],
                                 added: d["added"] as? String, revisedAt: d["revisedAt"] as? String,
                                 multi: d["multi"] as? Bool ?? false,
                                 gallery: gal.map { (img: $0.0, caption: $0.1, proto: $0.2) }, options: opts)
            bd.stamp = stamp(d)
            bd.built = d["built"] as? String
            bd.origin = BoardDecision.origin(from: d["from"] as? String ?? d["request"] as? String, why: bd.why)
            bd.deck = d["deck"] as? String; bd.topic = d["topic"] as? String ?? ""
            return bd
        }
        let deckList = (board["decks"] as? [[String: Any]] ?? []).map { d -> BoardDeck in
            var k = BoardDeck(id: str(d["id"]), title: str(d["title"]), why: str(d["why"]), added: d["added"] as? String, revisedAt: d["revisedAt"] as? String)
            k.origin = BoardDecision.origin(from: d["from"] as? String, why: "")
            k.topics = (d["topics"] as? [[String: Any]] ?? []).map { .init(name: str($0["name"]), pages: $0["pages"] as? [String] ?? []) }
            return k
        }
        if deckList != decks { decks = deckList }

        requirements = (board["requirements"] as? [[String: Any]] ?? []).flatMap { g in
            (g["items"] as? [[String: Any]] ?? []).map {
                Requirement(id: str($0["id"]), text: str($0["text"]), status: str($0["status"]), src: $0["src"] as? String,
                            area: str(g["area"]), group: str(g["h"]), evidence: $0["evidence"] as? String)
            }
        }

        let trackList = board["tracks"] as? [[String: Any]] ?? []
        let names = Set(trackList.map { str($0["name"]) })
        let f = Array((board["focus"] as? [String] ?? []).filter { names.contains($0) }.prefix(3))
        if f != focus { focus = f }
        chapters = trackList.map { t in
            Chapter(name: str(t["name"]), area: str(t["area"]), draft: t["draft"] as? Bool ?? false,
                    request: t["request"] as? String, objective: t["objective"] as? String)
        }
        roadmap = trackList.flatMap { t in
            (t["items"] as? [[Any]] ?? []).compactMap { pair -> RoadItem? in
                guard let text = pair.first as? String else { return nil }
                let meta = pair.count > 2 ? pair[2] as? [String: Any] : nil
                let area = (meta?["area"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? str(t["area"])
                return RoadItem(text: text, status: pair.count > 1 ? str(pair[1]) : "todo", track: str(t["name"]), area: area,
                                request: meta?["req"] as? String, forChapter: (meta?["for"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                doneAt: meta?["doneAt"] as? String,
                                movedAt: (meta?["moved"] ?? meta?["doneAt"] ?? meta?["at"]) as? String,
                                kindTag: (meta?["kind"] as? String).flatMap { RoadItem.kinds.contains($0) ? $0 : nil },
                                kindProposed: meta?["kindProposed"] as? Bool ?? false)
            }
        }
    }

    private func readShips(_ dir: String) {
        let del = BoardFiles.json(dir, "delivered.json")
        let items = (del as? [String: Any])?["items"] as? [[String: Any]] ?? (del as? [[String: Any]] ?? [])
        ships = items.map { it in
            var si = ShipItem(id: str(it["id"]), title: str(it["title"]), area: str(it["area"]), status: str(it["status"]),
                     what: (it["what"] as? [String])?.map { "- " + $0 }.joined(separator: "\n") ?? str(it["what"]), tested: it["tested"] as? [String] ?? [], howTo: it["howTo"] as? [String] ?? [],
                     tests: (it["tests"] as? [[String: Any]] ?? []).map {
                         ShipTest(label: str($0["label"]), url: $0["url"] as? String, check: $0["check"] as? String, img: $0["img"] as? String, run: TestRun($0["result"]),
                                  prod: ["prod", "production", "live"].contains(($0["when"] as? String ?? $0["stage"] as? String ?? "").lowercased())) },
                     issues: it["issues"] as? [String] ?? [],
                     shots: (it["shots"] as? [[String: Any]] ?? []).compactMap { s in (s["img"] as? String).map { (img: $0, caption: str(s["caption"])) } },
                     version: it["version"] as? Int ?? 1, updated: (it["updated"] ?? it["added"]) as? String)
            si.stamp = stamp(it)
            si.why = it["why"] as? String ?? ""
            si.repos = it["repos"] as? [String] ?? []
            si.choices = (it["choices"] as? [String] ?? []).map { $0.hasPrefix("choice:") ? String($0.dropFirst(7)) : $0 }
            si.reqs = (it["reqs"] as? [String] ?? []).map { $0.hasPrefix("req:") ? String($0.dropFirst(4)) : $0 }
            si.roads = (it["road"] as? [String]) ?? ((it["road"] as? String).map { [$0] } ?? [])
            si.kind = TestKind.of(it["kind"] as? String, urls: si.tests.compactMap(\.url))
            si.kindSaid = !((it["kind"] as? String) ?? "").isEmpty
            si.notesDone = it["notesDone"] as? [String] ?? []
            for x in (it["shots"] as? [[String: Any]] ?? []) + (it["tests"] as? [[String: Any]] ?? []) {
                if let img = x["img"] as? String, let r = BoardFiles.focusRect(x["focus"]) { si.focus[img] = r }
            }
            return si
        }.sorted { ($0.updated ?? "") > ($1.updated ?? "") }   // newest first, whatever the file order
    }

    /// Latest Claude conversation started for an item, if any.
    /// The newest session link of an item. Every card's session chip asks on every draw: one index per board change,
    /// not a walk through every link per card (Choices scroll budget).
    func lastLink(_ ref: String) -> SessionLink? {
        memoized("lastLinkIndex", durable: true) { () -> [String: SessionLink] in
            var m: [String: SessionLink] = [:]
            for l in links { m[l.item] = l }
            return m
        }[ref]
    }

    /// A session already took this answer: one was started on the item at or after your verdict.
    /// From then on the item is in Claude's court, not yours, even when that session has ended.
    func takenBySession(_ ref: String, since at: String?) -> Bool {
        guard let at else { return false }
        return links.contains { $0.item == ref && $0.started >= at }
    }

    func areaName(_ k: String) -> String { areas.first { $0.key == k }?.name ?? k }

    private var choices: [String: Any] { store["choices"] as? [String: Any] ?? [:] }

    func choiceMapEntry(_ key: String) -> [String: Any]? { choiceMap[key] }
    func verdict(_ key: String) -> Verdict {
        let c = choiceMap[key] ?? [:]
        return Verdict(pick: c["pick"], note: c["note"] as? String ?? "", at: c["at"] as? String, v: c["v"] as? Int,
                       parked: c["parked"] as? Bool ?? false)
    }

    // States, same rules as the web board.
    func isParked(_ d: BoardDecision) -> Bool { verdict(d.id).parked }
    /// Already built for the current answer: a build session started for it, a delivery names it (`choices`),
    /// or Claude marked it (`built`), after the pick. Changing the answer makes it buildable again.
    func isBuilt(_ d: BoardDecision) -> Bool {
        guard isDecided(d) else { return false }
        let at = verdict(d.id).at ?? ""
        if let b = d.built, b >= at { return true }
        if ships.contains(where: { $0.choices.contains(d.id) && ($0.updated ?? "") >= at }) { return true }
        return links.contains { $0.item == "choice:" + d.id && $0.intent == "build" && $0.started >= at }
    }

    /// When the choice last changed: added, revised, answered or built (the latest of them; dates and ISO times
    /// compare as text). Decided / All are ordered by it (request r261203-191528).
    func choiceUpdated(_ d: BoardDecision) -> String {
        [d.added, d.revisedAt, verdict(d.id).at, d.built].compactMap { $0 }.max() ?? ""
    }

    func isDecided(_ d: BoardDecision) -> Bool {
        let v = verdict(d.id)
        if v.parked { return false }
        if let r = d.revisedAt, let at = v.at, at < r { return false }
        if d.multi { return !((v.pick as? [Any])?.isEmpty ?? true) }
        return v.pickString != nil
    }
    /// ok | refine | broken | nil (to test) for the item's current version.
    func shipPick(_ s: ShipItem) -> String? {
        let v = verdict("ship:" + s.id)
        return v.v == s.version ? v.pickString : nil
    }
    /// Your card note on the current version (an older version's note shows in the "On v… you said" line).
    func shipNote(_ s: ShipItem) -> String { let v = verdict("ship:" + s.id); return v.v == s.version ? v.note : "" }

    /// Where an item stands for YOU.
    /// afterRelease: tested on stage / prod, not released yet, no verdict: it waits for the release, not for you.
    enum ShipState { case toTest, retest, waiting, ok, afterRelease }

    /// Per-test feedback on the current version: index → (ok, note).
    func testFeedback(_ s: ShipItem) -> [Int: (ok: Bool, note: String)] {
        let c = choiceMap["ship:" + s.id] ?? [:]
        guard (c["v"] as? Int) == s.version, let t = c["tests"] as? [String: Any] else { return [:] }
        var out: [Int: (Bool, String)] = [:]
        for (k, v) in t { if let i = Int(k), let d = v as? [String: Any] { out[i] = (d["ok"] as? Bool ?? false, d["note"] as? String ?? "") } }
        return out
    }

    /// The verdict that counts: only a verdict you pressed. Notes alone (per test or overall) never decide for you:
    /// the item stays in To test while you write, and Refine shows as "suggested" until you press it.
    func effectivePick(_ s: ShipItem) -> String? { shipPick(s) }

    /// Your verdict on an earlier version, when this one is new (a re-test).
    func previousVerdict(_ s: ShipItem) -> (v: Int, pick: String, note: String)? {
        let v = verdict("ship:" + s.id)
        guard let old = v.v, old < s.version, let pick = v.pickString else { return nil }
        return (old, pick, v.note)
    }

    /// Prod tests of a live item you have not marked yet / sent back (two tests per feature).
    func prodPending(_ s: ShipItem) -> Bool {
        guard s.status == "live" else { return false }
        let fb = testFeedback(s), refined = testRefines(s)
        return s.tests.indices.contains { s.tests[$0].prod && fb[$0]?.ok != true && !refined.contains($0) }
    }
    func prodRefined(_ s: ShipItem) -> Bool {
        guard s.status == "live" else { return false }
        return testRefines(s).contains { s.tests.indices.contains($0) && s.tests[$0].prod }
    }

    func shipState(_ s: ShipItem) -> ShipState {
        switch effectivePick(s) {
        // OK'd and live, with prod tests still to check: back in To test for them; one sent back: a fix to do.
        case "ok" where prodRefined(s): return .waiting
        case "ok" where prodPending(s): return .toTest
        case "ok": return .ok
        case "refine", "broken": return .waiting
        default:
            // Only when the delivery says so: a guessed stage / prod item may already be out there (status not kept up).
            if s.waitsForRelease { return .afterRelease }
            if prodChecked(s) { return .ok }     // "Looks right closes it", with or without the card's OK
            return previousVerdict(s) != nil ? .retest : .toTest
        }
    }

    /// What the next release takes: approved (OK) items, and stage / prod tests that can only be tried once out.
    /// Approved designs are built, never released.
    func goesInRelease(_ s: ShipItem) -> Bool {
        guard s.status != "live", s.releases else { return false }
        let st = shipState(s)
        return st == .ok || st == .afterRelease
    }

    // MARK: Writing (decisions.json only, same shape as the web board)

    /// Other options blended into the pick (choices[id].mix).
    func mix(_ d: BoardDecision) -> [String] {
        choiceMap[d.id]?["mix"] as? [String] ?? []
    }

    func setChoice(_ d: BoardDecision, pick: String?, note: String? = nil, mix: [String]? = nil) {
        update(d.id) { c in
            Self.startRevision(&c, revisedAt: d.revisedAt)
            if let pick { c["pick"] = pick }
            if let note { c["note"] = note }
            if let mix { c["mix"] = mix.isEmpty ? nil : mix }
            c["parked"] = nil
        }
    }

    /// Review → Send on a deck: the asking session now hears every pick of the deck, as one set (Decks.swift).
    func sendDeck(_ d: BoardDeck, note: String) {
        update("deck:" + d.id) { c in c["pick"] = "sent"; c["note"] = note.isEmpty ? nil : note }
    }

    func setChoiceMulti(_ d: BoardDecision, picks: [String], note: String) {
        update(d.id) { c in
            Self.startRevision(&c, revisedAt: d.revisedAt)
            c["pick"] = picks.isEmpty ? ["__note"] : picks
            c["note"] = note
            c["parked"] = nil
        }
    }

    func setParked(_ d: BoardDecision, _ parked: Bool) {
        update(d.id) { c in
            if parked { c["parked"] = true; c["parkedAt"] = Self.now() } else { c["parked"] = nil; c["parkedAt"] = nil }
        }
    }

    func setShip(_ s: ShipItem, pick: String?, note: String? = nil) {
        update("ship:" + s.id) { c in
            Self.startVersion(&c, s.version)
            if let pick { c["pick"] = pick }
            if let note { c["note"] = note }
        }
        if pick == "ok" { markBuilt(by: s) }
    }

    /// Your OK on a delivery marks the requirements it names (`reqs`) built, with the delivery as evidence.
    func markBuilt(by s: ShipItem) {
        let ids = s.reqs.filter { id in requirements.contains { $0.id == id && $0.status != "built" } }
        guard !ids.isEmpty else { return }
        let dir = project.boardDir, ev = "OK on To test · “\(s.title)” v\(s.version)"
        DispatchQueue.global(qos: .userInitiated).async {
            for id in ids { _ = SteerifyMCP.call("set_requirement_status", ["id": id, "status": "built", "evidence": ev], board: dir) }
            DispatchQueue.main.async { self.reload() }
        }
    }

    /// Per-test answer, same shape as the web board: tests["<i>"] = {ok: true} or {note: "…"}; nil clears it.
    func setTest(_ s: ShipItem, index: Int, ok: Bool? = nil, note: String? = nil, refine: Bool? = nil) {
        update("ship:" + s.id) { c in
            Self.startVersion(&c, s.version)
            var tests = c["tests"] as? [String: Any] ?? [:]
            let k = String(index)
            if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { tests[k] = ["note": note, "refine": true] }
            else if ok == true { tests[k] = ["ok": true] }
            else if refine == true || (note != nil && ((tests[k] as? [String: Any])?["refine"] as? Bool ?? false) && ok == nil) { tests[k] = ["refine": true] }
            else { tests[k] = nil }
            c["tests"] = tests
        }
    }

    /// Several per-test answers + the verdict and card note in ONE write (a teammate's answer used as yours,
    /// ShareTest.swift): back-to-back writes could reload a half-saved file and lose one.
    func setShipAnswer(_ s: ShipItem, tests: [Int: [String: Any]], pick: String?, note: String?) {
        update("ship:" + s.id) { c in
            Self.startVersion(&c, s.version)
            var t = c["tests"] as? [String: Any] ?? [:]
            for (i, v) in tests { t[String(i)] = v }
            c["tests"] = t
            if let pick { c["pick"] = pick }
            if let note { c["note"] = note }
        }
        if pick == "ok" { markBuilt(by: s) }
    }

    /// Tests you sent back with To refine (with or without words yet).
    func testRefines(_ s: ShipItem) -> Set<Int> {
        let c = choiceMap["ship:" + s.id] ?? [:]
        guard (c["v"] as? Int) == s.version, let t = c["tests"] as? [String: Any] else { return [] }
        return Set(t.compactMap { k, v in
            guard let i = Int(k), let d = v as? [String: Any] else { return nil }
            return (d["refine"] as? Bool ?? false) || !((d["note"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? i : nil
        })
    }

    /// Every note you left on a To test item's current version: the card note, per-test notes / To refine marks and
    /// notes pinned on its pictures. Claude gets all of them whatever verdict you press (request r261122-095541).
    struct ShipNotes {
        var overall = ""
        var tests: [(n: Int, note: String)] = []      // 1-based test number; "" = To refine without words
        var pins = 0
        var count: Int { (overall.isEmpty ? 0 : 1) + tests.count + pins }
        var isEmpty: Bool { count == 0 }
        /// "card note · test 2 · test 3 · 1 on a picture"
        var summary: String {
            var p: [String] = []
            if !overall.isEmpty { p.append("card note") }
            if !tests.isEmpty { p.append((tests.count == 1 ? "test " : "tests ") + tests.map { String($0.n) }.joined(separator: ", ")) }
            if pins > 0 { p.append("\(pins) on \(pins == 1 ? "a picture" : "pictures")") }
            return p.joined(separator: " · ")
        }
    }

    func shipNotes(_ s: ShipItem) -> ShipNotes {
        var out = ShipNotes()
        let v = verdict("ship:" + s.id)
        if v.v == s.version { out.overall = v.note.trimmingCharacters(in: .whitespacesAndNewlines) }
        let fb = testFeedback(s)
        out.tests = testRefines(s).sorted().map { ($0 + 1, fb[$0]?.note.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") }
        let raw = (choiceMap["ship:" + s.id]?["pins"] as? [[String: Any]]) ?? []
        out.pins = raw.filter { p in (p["v"] as? Int).map { $0 == s.version } ?? true }.count
        return out
    }

    /// A mockup's verdict (mockups/<id>/mockup.json): "ok" = Looks right on version `version`; nil clears it.
    func setMockup(_ id: String, version: Int, pick: String?, note: String? = nil) {
        update("mockup:" + id) { c in
            if let pick { c["pick"] = pick } else { c.removeValue(forKey: "pick") }; c["v"] = version
            if let note { c["note"] = note }
        }
    }

    func setRequirement(_ r: Requirement, pick: String, note: String? = nil) {
        update("req:" + r.id) { c in
            c["pick"] = pick
            if let note { c["note"] = note }
        }
    }

    func editPins(_ ref: String, _ change: (inout [[String: Any]]) -> Void) {
        update(Self.key(for: ref)) { c in
            var list = c["pins"] as? [[String: Any]] ?? []
            change(&list)
            for i in list.indices where list[i]["at"] == nil { list[i]["at"] = Self.now() }
            c["pins"] = list
        }
    }

    static func now() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date())
    }

    /// One save for many requirement verdicts (no racing writes).
    func setRequirements(_ rs: [Requirement], pick: String) {
        guard !rs.isEmpty else { return }
        reload()
        var all = choices
        var history = store["history"] as? [Any] ?? []
        let at = Self.now()
        for r in rs {
            var c = all["req:" + r.id] as? [String: Any] ?? [:]
            c["pick"] = pick; c["at"] = at
            all["req:" + r.id] = c
            history.append(["id": "req:" + r.id, "pick": pick, "text": "", "note": "", "at": at])
        }
        store["choices"] = all
        store["history"] = history
        save()
    }

    func clearRequirements(_ rs: [Requirement]) {
        reload()
        var all = choices
        for r in rs { all["req:" + r.id] = nil }
        store["choices"] = all
        save()
    }

    /// Settled: you agreed (status or verdict), it is a rule, or Claude verified it is built.
    func isConfirmed(_ r: Requirement) -> Bool {
        ["agreed", "rule", "built"].contains(r.status) || verdict("req:" + r.id).pickString == "agree"
    }
    func isOpen(_ r: Requirement) -> Bool { !isConfirmed(r) && verdict("req:" + r.id).pickString == nil }

    /// The roadmap chapter a requirements chapter is about (same words in the names), with its progress.
    func roadChapter(for group: String) -> (name: String, done: Int, total: Int)? {
        memoized("roadChapter:" + group, durable: true) { findRoadChapter(for: group) }
    }
    private func findRoadChapter(for group: String) -> (name: String, done: Int, total: Int)? {
        let gw = Self.words(group.replacingOccurrences(of: "\\(.*?\\)", with: "", options: .regularExpression))
        guard !gw.isEmpty else { return nil }
        var best: (String, Double)? = nil
        for t in Set(roadmap.map(\.track)) {
            let s = Double(gw.intersection(Self.words(t)).count) / Double(gw.count)
            if s > (best?.1 ?? 0) { best = (t, s) }
        }
        guard let b = best, b.1 >= 0.75 else { return nil }
        let p = ChapterProgress(roadmap.filter { $0.track == b.0 })   // the core, like the chapter header
        return (b.0, p.coreDone, p.core.count)
    }

    /// Several answers in one save (the phone's inbox): back-to-back `update`s re-read a file whose last save may still be
    /// on its way (save() is async) and drop the earlier answer.
    func updateMany(_ changes: [(key: String, change: (inout [String: Any]) -> Void)]) {
        guard !changes.isEmpty else { return }
        reload()
        var all = choices
        var history = store["history"] as? [Any] ?? []
        for (key, change) in changes {
            var c = all[key] as? [String: Any] ?? [:]
            change(&c)
            c["at"] = Self.now()
            all[key] = c
            history.append(["id": key, "pick": c["pick"] ?? NSNull(), "text": "", "note": c["note"] ?? "", "at": c["at"]!])
        }
        store["choices"] = all
        store["history"] = history
        save()
    }

    private func update(_ key: String, _ change: (inout [String: Any]) -> Void) {
        reload()                                     // never overwrite a newer save from the web board
        var all = choices
        var c = all[key] as? [String: Any] ?? [:]
        change(&c)
        c["at"] = Self.now()
        all[key] = c
        var history = store["history"] as? [Any] ?? []
        history.append(["id": key, "pick": c["pick"] ?? NSNull(), "text": "", "note": c["note"] ?? "", "at": c["at"]!])
        store["choices"] = all
        store["history"] = history
        save()
    }

    /// Through the board server when it runs (it backs up and pushes to git), else straight to the file.
    private func save() {
        guard let data = try? JSONSerialization.data(withJSONObject: store, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        let dir = project.boardDir, port = project.port
        DispatchQueue.global(qos: .userInitiated).async {
            if port > 0, BoardServers.isListening(port) {
                var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/decisions")!)
                req.httpMethod = "POST"
                req.httpBody = data
                let sem = DispatchSemaphore(value: 0)
                var ok = false
                URLSession.shared.dataTask(with: req) { _, r, _ in ok = (r as? HTTPURLResponse)?.statusCode == 204; sem.signal() }.resume()
                _ = sem.wait(timeout: .now() + 3)
                if ok { return }
            }
            let file = URL(fileURLWithPath: dir).appendingPathComponent("decisions.json")
            if let prev = try? Data(contentsOf: file) { try? prev.write(to: URL(fileURLWithPath: dir).appendingPathComponent("decisions.prev.json")) }
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: Watching

    private func watch() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        // File-level events: the paths say which files changed, so only those are read again (filesChanged).
        let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<BoardStore>.fromOpaque(info).takeUnretainedValue()
            var list: [String]? = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray) as? [String]
            for i in 0..<n where flags[i] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
                list = nil   // the system lost track: read everything that changed
            }
            if BoardStore.debug { FileHandle.standardError.write("fsevent \(me.project.id)@\(UInt(bitPattern: info) % 100000) \(list ?? ["(all)"])\n".data(using: .utf8)!) }
            DispatchQueue.main.async { MainActor.assumeIsolated { me.filesChanged(list) } }
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [project.boardDir] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    deinit {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
    }
}

/// What a file looks like on disk without reading it: a change of either means it was written.
struct FileSig: Equatable {
    var size: UInt64 = 0, mtime: Date?, inode: UInt64 = 0
    init(path: String) {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return }
        size = (a[.size] as? NSNumber)?.uint64Value ?? 0
        mtime = a[.modificationDate] as? Date
        inode = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0   // atomic writes replace the file
    }
}

/// Hash of ALL the bytes (Data.hashValue only looks at the first 80 bytes, so later edits went unseen).
private func stamp(_ obj: Any) -> Int {
    guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return 0 }
    var h = Hasher()
    d.withUnsafeBytes { h.combine(bytes: $0) }
    return h.finalize()
}

private func str(_ v: Any?) -> String { (v as? String) ?? (v.map { "\($0)" } ?? "") }

/// Board text can hold simple HTML (<b>, <a>, <br>). Turn it into plain text with **bold** kept for Markdown.
enum BoardText {
    static func plain(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "</?(b|strong)>", with: "**", options: .regularExpression)
        s = s.replacingOccurrences(of: "<link[^>]*>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (a, b) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")] { s = s.replacingOccurrences(of: a, with: b) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func attributed(_ html: String) -> AttributedString {
        (try? AttributedString(markdown: plain(html), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(plain(html))
    }
}

// MARK: - Item ↔ session links (sessions.json in the workspace, travels with git)

/// One Claude Code conversation started for a board item.
struct SessionLink: Codable, Hashable {
    var item: String            // "test:<id>", "choice:<id>", …
    var claudeSession: String   // Claude Code session id (UUID), resumable with `claude --resume`
    var intent: String
    var repo: String            // repo name from steerify.json
    var title: String?
    var started: String
    var by: String = "steerify"
    var dir: String? = nil      // the folder it ran in, when not the repo's checkout (feature worktree): resume needs it
}

enum SessionLinks {
    static func file(_ dir: String) -> URL { URL(fileURLWithPath: dir).appendingPathComponent("sessions.json") }

    static func load(_ dir: String) -> [SessionLink] {
        struct F: Codable { var links: [SessionLink] }
        guard let d = try? Data(contentsOf: file(dir)), let f = try? JSONDecoder().decode(F.self, from: d) else { return [] }
        return f.links
    }

    static func append(_ link: SessionLink, in dir: String) {
        struct F: Codable { var steerify = 1; var links: [SessionLink] }
        var all = load(dir)
        all.append(link)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let d = try? enc.encode(F(links: all)) { try? d.write(to: file(dir), options: .atomic) }
    }

    /// Is this Claude Code conversation still on this Mac (~/.claude/projects/*/<id>.jsonl)?
    static func resumable(_ id: String) -> Bool {
        // Asked per conversation on every draw of the empty session pane: one look at the disk per id every 30 s.
        resumeLock.lock(); defer { resumeLock.unlock() }
        if let hit = resumeCache[id], Date().timeIntervalSince(hit.at) < 30 { return hit.ok }
        let ok = onDisk(id)
        resumeCache[id] = (ok, Date())
        return ok
    }
    /// When a conversation last wrote to disk (about when its session closed); nil = it is not on this Mac any more.
    static func lastWrote(_ id: String) -> Date? {
        guard resumable(id) else { return nil }
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        for d in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            if let a = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("\(d)/\(id).jsonl").path), let m = a[.modificationDate] as? Date { return m }
        }
        return nil
    }
    private static let resumeLock = NSLock()
    nonisolated(unsafe) private static var resumeCache: [String: (ok: Bool, at: Date)] = [:]
    private static func onDisk(_ id: String) -> Bool {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return false }
        return dirs.contains { FileManager.default.fileExists(atPath: root.appendingPathComponent("\($0)/\(id).jsonl").path) }
    }
}

// MARK: - Notes pinned on visuals (stored with the item's verdict in decisions.json)

struct Pin: Hashable {
    let img: String; let x: Double; let y: Double; let note: String; let at: String?
    var opt: String? = nil          // choices: the option whose picture it is on
    var v: Int? = nil               // To test: the version it was pinned on
}

extension BoardStore {
    /// The decisions.json key that holds an item's verdict (and its pins).
    static func key(for ref: String) -> String {
        if ref.hasPrefix("test:") { return "ship:" + ref.dropFirst(5) }
        if ref.hasPrefix("choice:") { return String(ref.dropFirst(7)) }
        if ref.hasPrefix("req:") || ref.hasPrefix("mockup:") { return ref }
        return "pin:" + ref
    }

    /// The pins still open: on a To test item only those of its current version, on a choice only those left after
    /// Claude's last revision. Older ones are processed: they leave the card and the viewer (they stay in the file).
    func pins(_ ref: String) -> [Pin] {
        let c = choiceMap[Self.key(for: ref)] ?? [:]
        let all = (c["pins"] as? [[String: Any]] ?? []).compactMap {
            guard let img = $0["img"] as? String, let x = $0["x"] as? Double, let y = $0["y"] as? Double else { return nil }
            return Pin(img: img, x: x, y: y, note: $0["note"] as? String ?? "", at: $0["at"] as? String, opt: $0["opt"] as? String, v: $0["v"] as? Int)
        } as [Pin]
        if ref.hasPrefix("test:") {
            guard let cur = ships.first(where: { "test:" + $0.id == ref })?.version else { return all }
            return all.filter { ($0.v ?? cur) == cur }
        }
        if ref.hasPrefix("choice:"), let r = decisions.first(where: { "choice:" + $0.id == ref })?.revisedAt {
            return all.filter { ($0.at ?? r) >= r }
        }
        return all
    }

    /// Notes pinned on one option of a choice: saved with its id, or on its picture (shot or drawn mockup).
    func pins(_ d: BoardDecision, option o: BoardOption, picture: String? = nil) -> [Pin] {
        pins("choice:" + d.id).filter { $0.opt == o.id || $0.img == o.shot || (picture != nil && $0.img == picture) }
    }

    func addPin(_ ref: String, img: String, x: Double, y: Double, note: String, version: Int? = nil, option: String? = nil) {
        editPins(ref) { list in
            var p: [String: Any] = ["img": img, "x": (x * 1000).rounded() / 1000, "y": (y * 1000).rounded() / 1000, "note": note]
            if let version { p["v"] = version }
            if let option { p["opt"] = option }
            list.append(p)
        }
    }

    /// Change a pinned note's text in place (notes save as they are typed: no Save button).
    func setPinNote(_ ref: String, _ pin: Pin, note: String) {
        editPins(ref) { list in
            for i in list.indices where (list[i]["img"] as? String) == pin.img && (list[i]["x"] as? Double) == pin.x && (list[i]["y"] as? Double) == pin.y {
                list[i]["note"] = note
            }
        }
    }

    func removePin(_ ref: String, _ pin: Pin) {
        editPins(ref) { list in
            list.removeAll { ($0["img"] as? String) == pin.img && ($0["x"] as? Double) == pin.x && ($0["y"] as? Double) == pin.y }
        }
    }
}


extension Notification.Name {
    static let steerifyBoardReloaded = Notification.Name("SteerifyBoardReloaded")
    static let steerifyManifestChanged = Notification.Name("SteerifyManifestChanged")
}


// MARK: - Consolidation: what the board itself says about roadmap items (no tokens)

struct RoadProposal: Identifiable, Hashable {
    var id: String { item + "→" + to }
    let item: String           // exact roadmap text
    let from: String
    let to: String
    let evidence: String
    let sure: Bool             // explicit link (sure) or a strong text match (likely, unchecked by default)
    var fromCommit = false     // read from a recent commit (Local AI), never sure
    var fromSession = false    // read from a Claude session working on it (Local AI), never sure, never past wip
}

extension BoardStore {
    private static let stop: Set<String> = ["the", "and", "for", "with", "from", "this", "that", "via", "new", "now", "into", "only", "also", "when", "what"]
    static func words(_ s: String) -> Set<String> {
        // The same titles are split into words in loops (every chapter against every title): each text once.
        if let hit = wordCache.object(forKey: s as NSString) { return hit.words }
        let f = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let out = Set(f.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !stop.contains($0) })
        wordCache.setObject(WordSet(out), forKey: s as NSString)
        return out
    }
    private final class WordSet { let words: Set<String>; init(_ w: Set<String>) { words = w } }
    private static let wordCache: NSCache<NSString, WordSet> = { let c = NSCache<NSString, WordSet>(); c.countLimit = 5_000; return c }()

    /// Status the roadmap item should have, from its linked To test deliveries.
    func consolidation(track: String) -> [RoadProposal] {
        memoized("consolidation:" + track, durable: true) { computeConsolidation(track: track) }
    }
    private func computeConsolidation(track: String) -> [RoadProposal] {
        let order = ["todo": 0, "you": 1, "wip": 2, "review": 3, "done": 4]
        var out: [RoadProposal] = []
        // Indexes over the deliveries, built once per board change for every chapter (they were rebuilt per key
        // result: hundreds of key results × hundreds of deliveries, each slugged on every comparison).
        let byRoad = memoized("cons:byRoad", durable: true) { () -> [String: [ShipItem]] in
            var m: [String: [ShipItem]] = [:]
            for s in ships { for slug in Set(s.roads.map(BoardFiles.slug)) { m[slug, default: []].append(s) } }
            return m
        }
        let okWords = memoized("cons:okWords", durable: true) { ships.filter { effectivePick($0) == "ok" }.map { ($0, Self.words($0.title)) } }
        for r in roadmap where r.track == track && r.status != "done" {
            let linked = byRoad[BoardFiles.slug(r.text)] ?? []
            var best: (String, String, Bool)? = nil            // (to, evidence, sure)
            func consider(_ s: ShipItem, sure: Bool) {
                let pick = effectivePick(s)
                let to: String, ev: String
                if pick == "ok" { to = "done"; ev = "OK on To test · “\(s.title)” v\(s.version)\(s.status == "live" ? " · live" : "")" }
                else if pick == "refine" || pick == "broken" { to = "wip"; ev = "\(pick!) on “\(s.title)”" }
                else { to = "review"; ev = "on To test · “\(s.title)”" }
                if best == nil || (order[to] ?? 0) > (order[best!.0] ?? 0) || (sure && !best!.2) { best = (to, ev, sure) }
            }
            linked.forEach { consider($0, sure: true) }
            if linked.isEmpty {
                // Strong text match only (most of the words of the roadmap item in the delivery's title).
                let w = Self.words(r.text)
                if w.count >= 3 {
                    for (s, tw) in okWords {
                        let hit = Double(w.intersection(tw).count) / Double(w.count)
                        if hit >= 0.6 { consider(s, sure: false) }
                    }
                }
            }
            if let b = best, (order[b.0] ?? 0) > (order[r.status] ?? 0) || (b.0 == "wip" && r.status == "review") {
                out.append(RoadProposal(item: r.text, from: r.status, to: b.0, evidence: b.1, sure: b.2))
            } else if best == nil, let c = commitProposals.first(where: { $0.item == r.text && $0.from == r.status }) {
                out.append(c)          // no delivery says anything: what the commits say
            } else if best == nil, let c = sessionProposals.first(where: { $0.item == r.text && $0.from == r.status }) {
                out.append(c)          // nor the commits: what a session working on it says
            }
        }
        return out
    }

    /// Set roadmap statuses (item text → status) and reload. Returns the previous statuses (for undo).
    @discardableResult
    func setRoad(_ changes: [(String, String)]) -> [(String, String)] {
        let before = changes.compactMap { c in roadmap.first { $0.text == c.0 }.map { ($0.text, $0.status) } }
        let dir = project.boardDir
        DispatchQueue.global(qos: .userInitiated).async {
            for (item, st) in changes { _ = SteerifyMCP.call("set_roadmap_status", ["item": item, "status": st], board: dir) }
            DispatchQueue.main.async { self.reload() }
        }
        return before
    }

    /// Set key-result kinds (item text → kind, nil = back to the guess) and reload. Returns the previous tags (for undo).
    @discardableResult
    func setRoadKind(_ changes: [(String, String?)]) -> [(String, String?)] {
        let before = changes.compactMap { c in roadmap.first { $0.text == c.0 }.map { ($0.text, $0.kindTag) } }
        let dir = project.boardDir
        DispatchQueue.global(qos: .userInitiated).async {
            for (item, k) in changes { _ = SteerifyMCP.call("set_roadmap_kind", ["item": item, "kind": k ?? ""], board: dir) }
            DispatchQueue.main.async { self.reload() }
        }
        return before
    }

    func applyRoad(_ ps: [RoadProposal]) {
        let dir = project.boardDir
        DispatchQueue.global(qos: .userInitiated).async {
            for p in ps { _ = SteerifyMCP.call("set_roadmap_status", ["item": p.item, "status": p.to], board: dir) }
            DispatchQueue.main.async { self.reload() }
        }
    }
}

// MARK: - Chapter focus (request r261123-095911, choices focus-how-many: up to 3 in order · focus-filter-look: ★ chip)

extension BoardStore {
    static let maxFocus = 3
    /// 1-based place of a chapter in the focus, nil when it is not in focus.
    func focusRank(_ chapter: String) -> Int? { focus.firstIndex(of: chapter).map { $0 + 1 } }

    /// Put a chapter in focus (at the end) or take it off. Returns an error line to show, nil when it went through.
    @discardableResult
    func setFocus(_ chapter: String, on: Bool, done: ((String?) -> Void)? = nil) -> Bool {
        if on, !focus.contains(chapter), focus.count >= Self.maxFocus { done?("\(Self.maxFocus) chapters are in focus already: take one off first"); return false }
        let dir = project.boardDir
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SteerifyMCP.call("set_focus", ["chapter": chapter, "on": on], board: dir)
            DispatchQueue.main.async { self.reload(); done?(r.1 ? r.0 : nil) }
        }
        return true
    }

    /// Requests that belong to the focused chapters: the chapter's own request and the requests of its key results.
    private var focusRequests: Set<String> {
        memoized("focusRequests", durable: true) {
            var out = Set<String>()
            for c in chapters where focus.contains(c.name) { if let r = c.request { out.insert(r) } }
            for r in roadmap where focus.contains(r.track) { if let q = r.request { out.insert(q) } }
            return out
        }
    }
    private func trackOfRoad(_ text: String) -> String? {
        roadmap.first { $0.text == text || $0.id == BoardFiles.slug(text) }?.track
    }
    /// The focused chapter a board ref belongs to (test:, choice:, req:, road:, track:, request:), nil when none.
    func focusChapter(of ref: String) -> String? {
        guard !focus.isEmpty else { return nil }
        return memoized("focusOf:" + ref, durable: true) { () -> String? in
            let parts = ref.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            let id = parts[1]
            switch parts[0] {
            case "track": return focus.first { BoardFiles.slug($0) == id }
            case "road": return roadmap.first { $0.id == id }.map(\.track).flatMap { focus.contains($0) ? $0 : nil }
            case "request": return viaRequest(id)
            case "test":
                guard let s = ships.first(where: { $0.id == id }) else { return nil }
                for r in s.roads { if let t = trackOfRoad(r), focus.contains(t) { return t } }
                for c in s.choices { if let t = focusChapter(of: "choice:" + c) { return t } }
                return nil
            case "choice":
                guard let d = decisions.first(where: { $0.id == id }), let o = d.origin else { return nil }
                if o.hasPrefix("request:") { return viaRequest(String(o.dropFirst(8))) }
                return o.hasPrefix("road:") || o.hasPrefix("track:") ? focusChapter(of: o) : nil
            case "req":
                guard let r = requirements.first(where: { $0.id == id }) else { return nil }
                return focus.first { $0 == r.group || BoardFiles.slug($0) == BoardFiles.slug(r.group) }
            default: return nil
            }
        }
    }
    func inFocus(_ ref: String) -> Bool { focusChapter(of: ref) != nil }
    private func viaRequest(_ q: String?) -> String? {
        guard let q, focusRequests.contains(q) else { return nil }
        let f = focus
        return chapters.first { f.contains($0.name) && $0.request == q }?.name
            ?? roadmap.first { f.contains($0.track) && $0.request == q }?.track
    }
}
