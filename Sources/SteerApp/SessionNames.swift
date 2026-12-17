import AppKit
import FoundationModels

// MARK: - Session names (choice session-naming, pick A: Apple Intelligence, then Claude; request r261217-105952)
//
// A name is 2–3 words for the thing the session is about ("Offline Presentations"), at most 28 characters. No verb
// ("New ·", "Build ·"): the step says that. One name from request to ship:
//   1. at once: the words of the title (SessionName.short)
//   2. about a second later: Apple Intelligence, retried until the answer is a name, never two alike
//   3. once, at intake: Claude, who has seen the screenshot (update_request → name), kept in requests.json (nameBy)
// A name you typed (SessionLabels.swift) always wins: these only change the automatic one under it.

enum SessionNamer {
    static let maxLength = 28

    @available(macOS 26, *)
    @Generable struct Named {
        @Guide(description: "A label of 2 or 3 words in English, Title Case: the specific thing this message is about, then its topic. A noun phrase like a menu entry, never a sentence, question or verb.")
        var label: String
    }

    private static let examples: [(String, String)] = [
        ("Can users see their recipes without internet on the phone?", "Offline Recipes"),
        ("the timer should ring also when the screen is locked", "Timer Sound"),
        ("Non riesco a chiudere la finestra dei filtri", "Filter Window"),
        ("Ideas to make the shopping list cleaner? too many buttons", "Shopping List Buttons"),
        ("Emails for Rossi should go to the owner only", "Rossi Email Recipients"),
    ]
    private static let rules = """
        You label work sessions so the owner tells them apart at a glance in a list. You never answer the message, never do the work, never comment.
        Name the specific thing the message is about, in 2 or 3 words, English, Title Case. If it is a question, name its topic. Prefer the subject over the platform it runs on.
        Never use words that fit any session: New, Fix, Bug, Issue, Error, Update, Improvement, Enhancement, Feature, Request, Check, Design, UI, App, Status.
        Keep names of products, customers and tools when they tell it apart.
        Examples (from a cooking product, never reuse them):
        """ + "\n" + examples.map { "\"\($0.0)\" -> \($0.1)" }.joined(separator: "\n")

    /// Words that fit any session: they never tell one apart.
    private static let generic: Set<String> = ["new", "fix", "bug", "bugs", "issue", "issues", "update", "updates", "improvement", "improvements",
        "enhancement", "enhancements", "feature", "features", "request", "requests", "error", "errors", "problem", "ui", "ux", "app", "design",
        "status", "check", "functionality", "steerify"]
    /// A name with one of these is two things, or a cut sentence.
    private static let joiners: Set<String> = ["and", "or", "with", "without", "for", "to", "on", "in", "of", "when", "is", "are", "the", "a", "an", "&"]

    /// The message without links, marker digits and the lines Steerify adds.
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "[\u{2460}-\u{2473}]", with: " ", options: .regularExpression)
        t = t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { l in !l.isEmpty && !["Where:", "Version:", "Request from", "Screen:"].contains { l.hasPrefix($0) } }.joined(separator: "\n")
        return String(t.prefix(700))
    }

    /// An answer as a name, or nil when it is none: 2–3 telling words (`least` = 1 for Claude's), ≤ 28 characters.
    static func tidy(_ answer: String, least: Int = 2) -> String? {
        guard !answer.contains("?") else { return nil }
        var words: [String] = []
        for x in answer.split(whereSeparator: \.isWhitespace).map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’.,:;*#()")) }) where !x.isEmpty {
            let l = x.lowercased()
            if joiners.contains(l) { return nil }
            if generic.contains(l) || words.contains(where: { stem($0.lowercased()) == stem(l) }) { continue }
            words.append(x)
        }
        // Shouting only for short acronyms (CTA, MCP); a plain lowercase word gets its capital, "iPhone" stays.
        words = words.map { w in
            if w.count > 4, w == w.uppercased(), w.contains(where: \.isLetter), !w.contains(where: \.isNumber) { return w.prefix(1) + w.dropFirst().lowercased() }
            return w.first!.isLowercase && !w.dropFirst().contains(where: \.isUppercase) ? w.prefix(1).uppercased() + w.dropFirst() : w
        }
        guard (least...3).contains(words.count) else { return nil }
        let t = words.joined(separator: " ")
        return t.count <= maxLength && !examples.contains { $0.1.caseInsensitiveCompare(t) == .orderedSame } ? t : nil
    }
    private static func stem(_ w: String) -> String { w.count > 3 && w.hasSuffix("s") ? String(w.dropLast()) : w }

    /// What the namer reads, best first: the request's own words, then what it became on the board (a vague
    /// "check ui fix" became "Session column: …"); for any other item its title. Empty: it has its own name.
    static func texts(_ item: ItemRef, in p: Project) -> [String] {
        if item.kind == "request" {
            guard let r = RequestLog.load(p.boardDir).first(where: { $0.id == item.id }) else { return [] }
            let became = r.became.compactMap(ItemRef.init(ref:)).filter { ["road", "track", "test", "choice"].contains($0.kind) }
                .compactMap { BoardFiles.resolve($0, in: p).title.map(SessionName.subject) }
            return [r.text] + became.prefix(3)
        }
        guard ["test", "choice", "road", "req", "track", "reqs"].contains(item.kind) else { return [] }
        return item.title.map { [SessionName.subject($0)] } ?? []
    }

    /// A board title that starts with its own name ("First version: add, tick, delete") is named by it, no model needed.
    static func heading(_ title: String) -> String? {
        let p = title.components(separatedBy: ": ")
        return p.count > 1 ? tidy(p[0]) : nil
    }

    private static func key(_ text: String) -> String { "sname|" + LocalAI.hash(text) }
    static func cached(_ text: String) -> String? { LocalAI.cached(key(clean(text))) }

    /// The name Apple Intelligence gives this text; nil when it is off or the text is too vague ("fix this").
    /// `taken`: names of the other open sessions, lowercased.
    static func name(_ text: String, taken: Set<String> = [], title: Bool = false) async -> String? {
        if title, let h = heading(text), !taken.contains(h.lowercased()) { return h }
        let c = clean(text)
        guard c.count >= 6 else { return nil }
        if let hit = LocalAI.cached(key(c)), !taken.contains(hit.lowercased()) { return hit }
        guard LocalAI.ready, #available(macOS 26, *) else { return nil }
        for t in [0.0, 0.5, 0.8, 1.0] {
            let answer: String? = await LocalAI.Gate.shared.run {
                try? await LanguageModelSession(instructions: rules)
                    .respond(to: "Message to label:\n<<<\n\(c)\n>>>", generating: Named.self, options: GenerationOptions(temperature: t)).content.label
            }
            if let answer, let n = tidy(answer), !taken.contains(n.lowercased()) { LocalAI.remember(key(c), n); return n }
        }
        return nil
    }
}

extension AppModel {
    /// The request a board item came from: its name is the session's name all the way to the release.
    private func originRequest(_ item: ItemRef, in p: Project) -> BoardRequest? {
        let refs = item.kind == "request" ? [item.ref] : board(for: p).thread(of: item.ref).filter { $0.hasPrefix("request:") }
        guard refs.count == 1, let r = refs.first else { return nil }
        return RequestLog.cached(p.boardDir).first { "request:" + $0.id == r }
    }
    private func namesTaken(_ s: TerminalSession) -> Set<String> {
        Set(sessions.filter { $0.id != s.id && $0.projectId == s.projectId && $0.kind == .claude }.map { $0.title.lowercased() })
    }

    /// The name to show at once, without asking anyone.
    func quickName(_ item: ItemRef, in p: Project) -> String {
        if let t = originRequest(item, in: p)?.title { return SessionName.kept(t) }
        if item.kind != "request", let n = item.title.map(SessionName.subject).flatMap(SessionNamer.heading) { return n }
        for t in SessionNamer.texts(item, in: p) { if let n = SessionNamer.cached(t) { return n } }
        return SessionName.short(item.title ?? item.ref, intent: nil)
    }

    /// The better name, a moment later. `again`: named by the old rules, so ask once more (a name Claude gave stays).
    func nameSession(_ s: TerminalSession, again: Bool = false) async {
        guard s.kind == .claude, let ref = s.item, let p = projects.first(where: { $0.id == s.projectId }) else { return }
        let item = BoardFiles.resolve(ref, in: p)     // after a restart the item only has the saved short name
        if let r = originRequest(item, in: p), let t = r.title, r.nameBy == "claude" || r.nameBy == "ai" || !again {
            if !namesTaken(s).contains(t.lowercased()) { s.title = SessionName.kept(t); return }
        }
        let texts = SessionNamer.texts(item, in: p)
        if texts.isEmpty { if again { s.title = quickName(item, in: p) }; return }     // tasks and releases have their own name
        var found: String?
        for (i, t) in texts.enumerated() where found == nil { found = await SessionNamer.name(t, taken: namesTaken(s), title: item.kind != "request" || i > 0) }
        guard let n = found else { return }
        if item.kind == "request" {
            var mine = true
            RequestLog.edit(p.boardDir, id: item.id) { r in
                if r["nameBy"] as? String == "claude" { mine = false; return }   // Claude named it meanwhile
                r["title"] = n; r["nameBy"] = "ai"
            }
            guard mine else { return }
        }
        s.title = n
    }

    /// Claude's name for a request (update_request → name): every session on it takes it.
    func applyRequestName(_ name: String, request id: String, in p: Project) {
        for s in sessions where s.projectId == p.id && s.kind == .claude {
            guard let item = s.item, item.ref == "request:" + id || originRequest(item, in: p)?.id == id else { continue }
            s.title = name
        }
        sessionsChanged(); persistSessions(); publishStatus()
    }

    /// Once, on the first start with these rules: the sessions open now get their new names. Names you typed stay.
    func renameOpenSessionsOnce() {
        guard !Prefs.store.bool(forKey: "sessionNamesV2") else { return }
        let open = sessions.filter { $0.kind == .claude && $0.item != nil }
        Task { @MainActor in
            for s in open where sessions.contains(where: { $0.id == s.id }) { await nameSession(s, again: true) }
            Prefs.store.set(true, forKey: "sessionNamesV2")
            sessionsChanged(); persistSessions(); publishStatus()
        }
    }
}

// MARK: - Test hook: `Steerify --name-check <workspace folder> [n]`: the last n requests through the namer, one line each.
enum SessionNameCheck {
    @MainActor static func run(_ folder: String, _ n: Int) async {
        guard let p = ProjectStore.read(folder) else { print("no steerify.json in \(folder)"); return }
        let reqs = RequestLog.load(p.boardDir).prefix(n)
        var named = 0, taken = Set<String>()
        let t0 = Date()
        for r in reqs {
            var a: String?, from = 0
            for t in SessionNamer.texts(ItemRef(ref: "request:" + r.id)!, in: p) where a == nil { a = await SessionNamer.name(t, taken: taken, title: from > 0); from += 1 }
            if let a { named += 1; taken.insert(a.lowercased()) }
            print("\(a ?? "—")\(a != nil && from > 1 ? " ·board" : "")\t\(SessionName.requestWords(r.text))\t\(r.id)\t\(r.text.replacingOccurrences(of: "\n", with: " ").prefix(110))")
        }
        print("NAMED \(named) of \(reqs.count) · \(String(format: "%.1f", Date().timeIntervalSince(t0) / Double(max(1, reqs.count)))) s each")
        fflush(stdout)
    }
}

// MARK: - Test hook: `--background --flow-demo <refs> --names-demo`: the sessions get names as older versions saved them,
// the 1st one typed by you; then a restart's reading, the one-time rename, and Claude's name for a request, each logged.
enum SessionNamesDemo {
    static func log(_ s: String) { FileHandle.standardError.write(("[names] " + s + "\n").data(using: .utf8)!) }
    @MainActor static func run(_ m: AppModel) {
        guard CommandLine.arguments.contains("--background"), let p = m.project else { return }
        let list = m.sessions(of: p.id)
        for (i, s) in list.enumerated() { s.title = ["New · ", "Build · ", "Resume · "][i % 3] + "Invoice notification only admin \(i)" }
        list.first?.customName = "My own name"
        log("saved:    " + list.map(\.autoTitle).joined(separator: " | "))
        let once = list.map { SessionName.kept($0.autoTitle) }
        log("restart:  " + once.joined(separator: " | "))
        log("restart 2 changes nothing: \(once.map(SessionName.kept) == once)")
        Prefs.store.removeObject(forKey: "sessionNamesV2")
        m.renameOpenSessionsOnce()
        Task { @MainActor in
            while !Prefs.store.bool(forKey: "sessionNamesV2") { try? await Task.sleep(for: .milliseconds(200)) }
            log("renamed:  " + list.map(\.title).joined(separator: " | ") + " (automatic under yours: \(list.first?.autoTitle ?? "-"))")
            log("never two alike: \(Set(list.map { $0.autoTitle.lowercased() }).count == list.count)")
            for s in list.prefix(2) where s.item?.kind == "request" { m.testUI(["board": p.boardDir, "request": s.item!.id, "name": "Claude Says"]) }
            log("claude:   " + list.map(\.title).joined(separator: " | ") + " (automatic under yours: \(list.first?.autoTitle ?? "-"))")
            NSApp.terminate(nil)
        }
    }
}
