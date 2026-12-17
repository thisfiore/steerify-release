import SwiftUI

// Set up in 20 seconds, then a request or a roadmap (request r261210-183905, choice setup-20s A).
//
// Pressing Set up no longer starts a ~10 min interview. Steerify reads the project itself (README head, package files,
// the last 20 commits, the top-level folders: a few ms) and hands that digest to Claude in the brief, so Claude reads
// nothing: it writes the goal + areas with one `set_project` call and stops. No run, no screenshots, no questions.
// Meanwhile the window shows "What first?": one line of what Claude understood (with Fix) and three starts:
//   Fix a bug · New feature → + Request for this project, kind preset (the request's own session does the work);
//   Build my roadmap        → the deep pass (reads further, at most one question, drafts the first chapter).
// The time from the press to the goal landing is logged (setup-times.jsonl) and shown ("Read in 14 s").

enum SetupStart {
    /// What you picked on What first? (per Mac): bug · feature · roadmap · later. nil = not yet.
    static let key = "setupStart"
    static func chosen(_ id: String) -> String? { (Prefs.store.dictionary(forKey: key) as? [String: String])?[id] }
    static func choose(_ id: String, _ how: String) {
        var d = Prefs.store.dictionary(forKey: key) as? [String: String] ?? [:]
        d[id] = how
        Prefs.store.set(d, forKey: key)
        NotificationCenter.default.post(name: .setupSkipped, object: nil)   // SetupGate re-reads the phase
    }

    /// When Set up was pressed (this run of the app) and how long the read took, for "Read in N s" + the log.
    @MainActor static var pressedAt: [String: Date] = [:]
    @MainActor static var tookSeconds: [String: Double] = [:]

    @MainActor static func pressed(_ id: String) { pressedAt[id] = Date(); tookSeconds[id] = nil }

    /// The goal landed: log the time once (Mac-level setup-times.jsonl: the chapter's ≤ 20 s budget, measured).
    @MainActor static func landed(_ p: Project, repoKind: String) {
        guard tookSeconds[p.id] == nil, let t0 = pressedAt[p.id] else { return }
        let s = Date().timeIntervalSince(t0)
        tookSeconds[p.id] = s
        let entry: [String: Any] = ["at": BoardStore.now(), "project": p.id, "seconds": (s * 10).rounded() / 10,
                                    "budget": 20, "ok": s <= 20, "repo": repoKind,
                                    "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"]
        let file = ProjectStore.dir.appendingPathComponent("setup-times.jsonl")
        guard let d = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(d + Data("\n".utf8)); try? h.close() }
        else { try? (d + Data("\n".utf8)).write(to: file) }
    }

    /// A recipe project keeps its interview (the reader is not technical; Recipes.swift); every other project is fast.
    static func isFast(_ p: Project) -> Bool { Recipe.of(p) == nil }

    /// The line Claude gets with `/steerify init setup:<id>`: the digest, and what to do with it.
    static func brief(_ p: Project) -> String {
        "FAST SETUP (≤ 20 s, choice setup-20s): Steerify already read the project for you, below. Do NOT read files, run "
            + "anything, take screenshots or ask questions. Write the goal (one line: what it is, for whom) and the areas "
            + "(one per real part, each mapped to its repo) with ONE call to the steerify MCP tool set_project, then stop "
            + "with one short line. The user is already choosing how to start (fix a bug, new feature, build the roadmap).\n\n"
            + SetupDigest.make(p)
    }

    /// Build my roadmap: the deep pass, in a fresh conversation at the normal effort (the fast one ran at low).
    @MainActor static func roadmap(model: AppModel, board: BoardStore) {
        let p = board.project
        choose(p.id, "roadmap")
        for s in model.sessions where s.projectId == p.id && s.covers("setup:" + p.id) && s.running { model.close(s) }
        _ = model.start(projectId: p.id, item: ProjectSetup.ref(p), intent: .initialize,
                        dry: CommandLine.arguments.contains("--dry-sessions"),
                        extraBrief: "ROADMAP PASS: the user pressed Build my roadmap on What first?. The goal and areas are "
                            + "already on the board. Follow First setup → Build my roadmap in the steerify skill.",
                        fresh: true)
    }

    /// Fix on the snapshot line: Claude corrects the goal / areas from your words (the setup session, or a new one).
    @MainActor static func fix(model: AppModel, board: BoardStore, text: String) {
        let p = board.project
        let line = "/steerify init setup:\(p.id) fix — the user corrected the snapshot: \(text). Update goal and areas "
            + "with set_project, nothing else, then stop."
        if let s = model.sessions.first(where: { $0.projectId == p.id && $0.covers("setup:" + p.id) && $0.running }) {
            s.submit(line)
        } else {
            _ = model.start(projectId: p.id, item: ProjectSetup.ref(p), intent: .initialize,
                            dry: CommandLine.arguments.contains("--dry-sessions"), extraBrief: line, effort: .low,
                            allow: ["mcp__steerify__set_project"])
        }
    }
}

// MARK: - The digest: what Claude would have spent a minute reading, gathered by Steerify in milliseconds

enum SetupDigest {
    static let packageFiles = ["package.json", "Package.swift", "pyproject.toml", "requirements.txt", "Cargo.toml", "go.mod",
                               "Gemfile", "composer.json", "pubspec.yaml", "build.gradle", "build.gradle.kts", "Podfile",
                               "app.json", "vercel.json", "netlify.toml", "Dockerfile", "docker-compose.yml", "fly.toml",
                               "steerify.json", "CLAUDE.md"]

    static func make(_ p: Project, limit: Int = 9000) -> String {
        var out = "PROJECT \(p.name)\n"
        let repos = p.repos.filter(\.exists).prefix(4)
        if repos.isEmpty { return out + "No folder on this Mac yet: write a goal from the name only, no areas.\n" }
        for r in repos {
            out += "\n== repo \(r.name) (\(r.path))\n"
            let url = URL(fileURLWithPath: r.path, isDirectory: true)
            let fm = FileManager.default
            let names = ((try? fm.contentsOfDirectory(atPath: r.path)) ?? []).filter { !$0.hasPrefix(".") || $0 == ".github" }.sorted()
            if names.isEmpty { out += "Empty folder: a new project. Goal from the name; no areas yet.\n"; continue }
            out += "top level: " + names.prefix(40).map { n in
                var d: ObjCBool = false
                fm.fileExists(atPath: url.appendingPathComponent(n).path, isDirectory: &d)
                return d.boolValue ? n + "/" : n
            }.joined(separator: " ") + (names.count > 40 ? " …" : "") + "\n"
            if let readme = names.first(where: { $0.lowercased().hasPrefix("readme") }) {
                out += "-- \(readme) (head)\n" + head(url.appendingPathComponent(readme), lines: 60, chars: 2600) + "\n"
            }
            for f in packageFiles where names.contains(f) {
                out += "-- \(f) (head)\n" + head(url.appendingPathComponent(f), lines: f == "package.json" ? 40 : 20, chars: 1200) + "\n"
            }
            if let log = git(r.path, ["log", "--oneline", "--no-decorate", "-20"]), !log.isEmpty {
                let when = git(r.path, ["log", "-1", "--format=%cr"]) ?? ""
                out += "-- git log -20 (last commit \(when))\n" + log + "\n"
            }
            if out.count > limit { break }
        }
        // Past Claude Code conversations Steerify linked when Set up was pressed: their first asks say what is in flight.
        let past = (BoardFiles.json(p.boardDir, "sessions.json") as? [String: Any])?["links"] as? [[String: Any]] ?? []
        let titles = past.filter { ($0["item"] as? String ?? "").hasPrefix("past:") }.compactMap { $0["title"] as? String }.prefix(8)
        if !titles.isEmpty { out += "\n== past Claude conversations here (first asks)\n" + titles.map { "- " + $0 }.joined(separator: "\n") + "\n" }
        return String(out.prefix(limit))
    }

    static func head(_ url: URL, lines: Int, chars: Int) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: chars * 2)) ?? Data()
        let s = String(decoding: data, as: UTF8.self)
        return String(s.split(separator: "\n", omittingEmptySubsequences: false).prefix(lines).joined(separator: "\n").prefix(chars))
    }

    static func git(_ dir: String, _ args: [String]) -> String? {
        guard FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(".git")) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
}

// MARK: - What first? (the screen right after the press)

struct SetupFirst: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var board: BoardStore
    @State private var fixing = false
    @State private var fixText = ""
    @State private var sentFix = false
    @State private var prompt: SetupPrompt?

    private var p: Project { board.project }
    private var read: Bool { !board.goal.trimmingCharacters(in: .whitespaces).isEmpty }
    private var session: TerminalSession? {
        model.sessions.first { $0.projectId == p.id && $0.covers("setup:" + p.id) && $0.running }
    }

    var body: some View {
        ZStack {
            VStack(spacing: S(12)) {
                ForEach(0..<5, id: \.self) { _ in RoundedRectangle(cornerRadius: 14).fill(Brand.panel).frame(height: S(64)) }
                Spacer()
            }
            .padding(S(24)).opacity(0.35).blur(radius: 1.5)
            Color.black.opacity(0.55)

            VStack(spacing: S(16)) {
                snapshot
                Text("What first?").font(.system(size: S(24), weight: .bold)).foregroundStyle(.white)
                HStack(spacing: S(12)) {
                    start("Fix a bug", "Claude fixes it", RequestKind.fix.color, "bug") { request(.fix, "bug") }
                    start("New feature", "Claude plans it", RequestKind.feature.color, "plus") { request(.feature, "feature") }
                    start("Build my roadmap", "Drafts chapters", Brand.claude, "road") {
                        SetupStart.roadmap(model: model, board: board)
                    }
                }
                Button("Later, just show me the board") { SetupStart.choose(p.id, "later") }
                    .buttonStyle(.plain).font(.system(size: S(11.5))).foregroundStyle(Brand.mute).underline()
                    .help("The board; Fix a bug, New feature and the roadmap stay one click away (+ Request, Roadmap)")
            }
            .padding(.horizontal, S(32)).padding(.vertical, S(26))
            .frame(width: S(820))
            .background(Brand.panel)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(Brand.line2))
            .shadow(color: .black.opacity(0.7), radius: 40, y: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.bg)
        .onChange(of: board.goal) {
            if read { SetupStart.landed(p, repoKind: repoKind) }
            // Test hook: `--setup-pick bug|feature|roadmap` presses that start 1 s after the goal lands.
            if read, let i = CommandLine.arguments.firstIndex(of: "--setup-pick"), i + 1 < CommandLine.arguments.count {
                let how = CommandLine.arguments[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    switch how {
                    case "bug": request(.fix, "bug")
                    case "feature": request(.feature, "feature")
                    case "roadmap": SetupStart.roadmap(model: model, board: board)
                    default: SetupStart.choose(p.id, "later")
                    }
                }
            }
        }
        .onAppear { if read { SetupStart.landed(p, repoKind: repoKind) } }
        // Claude Code asks to trust a new folder before it starts (default: "No, exit"), hidden behind this screen:
        // read the setup session's screen and ask here instead (see trustRow).
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            guard !read, let s = session else { if prompt != nil { prompt = nil }; return }
            let rows = s.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 40))?.rows.map(\.text) ?? []
            let p = SetupPrompt.answered[s.id].map({ Date().timeIntervalSince($0) < 5 }) == true ? nil
                : SetupPrompt.read(rows, waiting: s.status == .waiting)
            if p != prompt { prompt = p }
            // Test hook: `--setup-trust` presses "Yes, I trust it" as soon as the question shows (scripts, test copies).
            if let p, p.trust, CommandLine.arguments.contains("--setup-trust") { SetupPrompt.trust(s, p); prompt = nil }
        }
    }

    private var repoKind: String {
        let names = p.repos.first.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        return names.filter { !$0.hasPrefix(".") }.isEmpty ? "empty" : "code"
    }

    /// One line: reading (with the seconds ticking) → what Claude understood + Fix.
    @ViewBuilder private var snapshot: some View {
        VStack(alignment: .leading, spacing: S(8)) {
            if read {
                HStack(alignment: .top, spacing: S(10)) {
                    PixelIcon(name: "check", size: S(12)).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(board.goal).font(.system(size: S(13), weight: .semibold)).foregroundStyle(Brand.ink)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Text(facts).font(.system(size: S(11.5))).foregroundStyle(Brand.mute).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button(fixing ? "Cancel" : "Fix") { fixing.toggle(); sentFix = false }
                        .buttonStyle(.plain).font(.system(size: S(11.5), weight: .semibold)).foregroundStyle(Brand.claude).underline()
                        .help("Tell Claude what it got wrong: it corrects the goal and areas")
                }
                if fixing {
                    HStack(spacing: S(8)) {
                        TextField("What is wrong? e.g. it's an iPhone app, not a website", text: $fixText)
                            .textFieldStyle(.roundedBorder).font(.system(size: S(12)))
                            .onSubmit(sendFix)
                        ActionButton(title: "Send", primary: true) { sendFix() }.disabled(fixText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if sentFix { Text("Sent: Claude corrects it in a few seconds.").font(.system(size: S(11))).foregroundStyle(Brand.green) }
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let s = SetupStart.pressedAt[p.id].map { Int(ctx.date.timeIntervalSince($0)) } ?? 0
                    HStack(spacing: S(10)) {
                        ProgressView().controlSize(.small)
                        Text(s > 0 ? "Claude is reading \(p.name)… \(s) s" : "Claude is reading \(p.name)…")
                            .font(.system(size: S(13), weight: .semibold)).foregroundStyle(Brand.ink)
                        Spacer(minLength: 0)
                        Text(s > 25 ? "Taking longer than usual: start anyway" : "You can start already")
                            .font(.system(size: S(11))).foregroundStyle(Brand.mute)
                    }
                }
                if session == nil {
                    Text("The setup session is not running.").font(.system(size: S(11))).foregroundStyle(Brand.amber)
                }
                if let prompt { promptRow(prompt) }
            }
        }
        .padding(S(12)).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Brand.bg))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(read ? Brand.green.opacity(0.5) : Brand.line))
        .animation(.easeOut(duration: 0.3), value: read)
    }

    /// Claude waits on a question in its terminal: trust this folder (answered here), or anything else (open the session).
    @ViewBuilder private func promptRow(_ q: SetupPrompt) -> some View {
        HStack(spacing: S(10)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(q.trust ? "Claude asks: do you trust this folder?" : "Claude needs you in its session")
                    .font(.system(size: S(12.5), weight: .semibold)).foregroundStyle(Brand.amber)
                Text(q.trust ? "It reads and edits files in \(p.repos.first.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? p.name)."
                             : "It asked something only you can answer.")
                    .font(.system(size: S(11))).foregroundStyle(Brand.mute).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if q.trust, let s = session {
                ActionButton(title: "Yes, I trust it", primary: true) { SetupPrompt.trust(s, q); prompt = nil }
                    .help("Answers Claude Code's folder trust question with Yes")
            } else {
                ActionButton(title: "Open the session") {
                    ProjectSetup.leftLive.insert(p.id)
                    NotificationCenter.default.post(name: .setupSkipped, object: nil)
                }
            }
        }
        .padding(.top, S(4))
    }

    private var facts: String {
        var bits: [String] = []
        if let t = SetupStart.tookSeconds[p.id] { bits.append("Read in \(Int(t.rounded())) s") }
        let areas = board.areas.map(\.name)
        if !areas.isEmpty { bits.append("Areas " + areas.joined(separator: " · ")) }
        let past = board.links.filter { $0.item.hasPrefix("past:") }.count
        if past > 0 { bits.append("\(past) past chat\(past == 1 ? "" : "s") linked") }
        return bits.joined(separator: "  ·  ")
    }

    private func start(_ title: String, _ sub: String, _ color: Color, _ icon: String, _ go: @escaping () -> Void) -> some View {
        PixelCTA(title: title, subtitle: sub, color: color, icon: icon, fullWidth: true, action: go)
            .frame(maxWidth: .infinity)
    }

    private func request(_ kind: RequestKind, _ how: String) {
        SetupStart.choose(p.id, how)
        model.requestKindSeed = kind
        model.requestProjectId = p.id
    }

    private func sendFix() {
        let t = fixText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        SetupStart.fix(model: model, board: board, text: t)
        fixText = ""; fixing = false; sentFix = true
    }
}

/// A question Claude Code shows in the setup session's terminal before it can work.
struct SetupPrompt: Equatable {
    var trust: Bool
    /// Arrow presses from the highlighted option (❯) to the "Yes" one (+ down, − up).
    var moves = 0

    static func read(_ rows: [String], waiting: Bool) -> SetupPrompt? {
        let low = rows.map { $0.lowercased() }
        if low.contains(where: { $0.contains("trust this folder") || $0.contains("do you trust") || $0.contains("one you trust") }) {
            let cursor = low.lastIndex(where: { $0.contains("❯") })
            let yes = low.lastIndex(where: { $0.contains("yes") && ($0.contains("trust") || $0.contains("proceed")) })
            guard let cursor, let yes else { return SetupPrompt(trust: true, moves: 0) }
            return SetupPrompt(trust: true, moves: yes - cursor)
        }
        return waiting ? SetupPrompt(trust: false) : nil
    }

    /// Move to "Yes, I trust this folder" and press Enter, one key at a time (a burst arrives as a paste).
    @MainActor static var answered: [UUID: Date] = [:]
    @MainActor static func trust(_ s: TerminalSession, _ q: SetupPrompt) {
        if let t = answered[s.id], Date().timeIntervalSince(t) < 5 { return }   // once: the screen clears a moment later
        answered[s.id] = Date()
        let key = q.moves >= 0 ? "\u{1b}[B" : "\u{1b}[A"
        let n = abs(q.moves)
        for i in 0..<n { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12 * Double(i)) { s.view.send(txt: key) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12 * Double(n) + 0.2) { s.view.send(txt: "\r") }
    }
}
