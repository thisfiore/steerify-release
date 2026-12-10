import SwiftUI
import AppKit

// MARK: - Cloud start for the iPhone (choice phone-develop → cloud-start-setup: GitHub issue, one click)
//
// One Claude Code routine per project, on the project's code repo, fired by GitHub: an issue labelled `steerify`
// opened → a cloud session works on it. "Set up" runs Claude Code in the background (your Claude login on this Mac)
// to create the routine and its GitHub trigger, makes the label with the GitHub CLI, and records it in
// steerify.json → cloud {routine, repo, label}. No secret anywhere: the phone opens the issue with the GitHub access
// it already has, and reads `cloud` from steerify.json on GitHub (no new pairing code needed).

enum CloudRoutine {
    struct Config: Equatable { var routine: String; var repo: String; var label: String }
    static let label = "steerify"

    /// steerify.json → cloud.
    static func of(_ p: Project) -> Config? {
        guard let d = FileManager.default.contents(atPath: p.manifest),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let c = o["cloud"] as? [String: Any], let r = c["routine"] as? String, let repo = c["repo"] as? String else { return nil }
        return Config(routine: r, repo: repo, label: c["label"] as? String ?? label)
    }
    static func save(_ c: Config?, _ p: Project) {
        ProjectStore.setManifestKey(p, "cloud", c.map { ["routine": $0.routine, "repo": $0.repo, "label": $0.label, "via": "github-issue"] })
    }
    static func page(_ c: Config) -> URL { URL(string: "https://claude.ai/code/routines/\(c.routine)")! }

    /// The repos the routine clones: the project's code repos on GitHub (steerify.json → repos[].git), else the
    /// board's repo; a board kept in its own repo is added so the session can read the item. The first one gets the issues.
    static func repos(_ p: Project, boardRepo: String?) -> [String] {
        var out = p.repos.compactMap { $0.git.flatMap(PhonePairing.githubRepo) }
        if let b = boardRepo, !out.contains(b) { out.append(b) }
        return out
    }

    /// The routine's own prompt: the issue body is the brief (the phone writes it, see Starts.swift in the iOS app).
    static let prompt = """
    You are started by Steerify: someone opened a GitHub issue labelled `steerify` on this repository from Steerify for iPhone. That issue's body is your brief: do exactly what it says, on this repository.

    First, before any other work: post one comment on that issue with your Claude Code session link (the https://claude.ai/code/session_... address of this session), as the line `Claude session: <link>`, so the phone can open this conversation. Use the GitHub tools you have (gh, or the API).
    When you open the pull request, put `Closes #<issue number>` in its body too.
    """

    enum Step: Equatable { case idle, working(String), failed(String) }
    struct Problem: Error { let why: String }

    /// Creates the routine + its GitHub trigger (Claude Code, headless) and the label (GitHub CLI); saves `cloud`.
    static func setUp(_ p: Project, repos: [String], progress: @escaping @MainActor (String) -> Void) async -> Result<Config, Problem> {
        guard let main = repos.first else { return .failure(Problem(why: "This project has no GitHub repo.")) }
        await progress("Making the label on \(main)…")
        _ = run(ghPath(), ["label", "create", label, "--repo", main, "--color", "D97757", "--force",
                           "--description", "Started from Steerify for iPhone (cloud run)"], timeout: 30)
        guard let claude = claudePath() else { return .failure(Problem(why: "Claude Code is not installed on this Mac (claude not found).")) }
        let create: [String: Any] = [
            "name": "Steerify: cloud start · \(p.name)", "enabled": true, "persist_session": false, "clear_mcp_connections": true,
            "job_config": ["ccr": [
                "events": [["data": ["message": ["role": "user", "content": prompt], "parent_tool_use_id": NSNull(), "session_id": "",
                                     "type": "user", "uuid": UUID().uuidString.lowercased()]]],
                "session_context": ["allowed_tools": ["Bash", "Read", "Write", "Edit", "Glob", "Grep", "WebFetch", "Skill", "TodoWrite"],
                                    "sources": repos.map { ["git_repository": ["url": "https://github.com/\($0)"]] }]]]]
        let hook: [String: Any] = ["hook_type": "app", "source": "github", "scope_id": "github.com/\(main)", "events": ["issues.opened"],
                                   "routine_trigger_id": "<ID>",
                                   "filter": ["clauses": [["field": "issue.labels", "op": "FILTER_OP_IN", "values": [label]]]]]
        func json(_ o: Any) -> String { String(data: (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])) ?? Data(), encoding: .utf8) ?? "{}" }
        let ask = """
        Set up a Steerify cloud start with the RemoteTrigger tool. Do exactly these two calls, nothing else.
        1. RemoteTrigger action "create" with this body: \(json(create))
           If it is refused because job_config.ccr.environment_id is missing, call RemoteTrigger "list", take the environment_id of any existing routine (job_config.ccr.environment_id), add it and create again.
        2. RemoteTrigger action "create_webhook_trigger" with this body, <ID> replaced by the new trigger id: \(json(hook))
        Then reply with exactly one line: `OK <trigger id>` if both worked, or `FAIL <short reason>` (for example the Claude GitHub app is not installed on \(main)).
        """
        await progress("Claude Code is creating the routine (about 30 s)…")
        guard let out = run(claude, ["-p", "--allowedTools", "RemoteTrigger", "--output-format", "text"], stdin: ask, timeout: 240) else {
            return .failure(Problem(why: "Claude Code did not answer. Check you are logged in (claude auth login)."))
        }
        let last = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.hasPrefix("OK ") || $0.hasPrefix("FAIL") } ?? ""
        if last.hasPrefix("OK "), let r = last.range(of: #"trig_[A-Za-z0-9]+"#, options: .regularExpression) {
            let c = Config(routine: String(last[r]), repo: main, label: label)
            save(c, p)
            BoardScript.install(p.boardDir)   // cloud intake runs draft chapters and choices with it
            return .success(c)
        }
        return .failure(Problem(why: last.hasPrefix("FAIL") ? String(last.dropFirst(4)).trimmingCharacters(in: .whitespaces) : "Claude Code could not create the routine."))
    }

    /// Cloud intake drafts (choice cloud-board-intake): open PRs carrying a Steerify marker that change only the board.
    /// The iPhone merges them while it is open; the Mac does it too, so a draft never waits for the phone. Same rule as
    /// the phone (CloudStart.mergeBoardPR). Runs off the main thread; returns how many it merged.
    static func mergeBoardDrafts(boardDir: String, repos: [String]) -> Int {
        guard let root = run("/usr/bin/git", ["-C", boardDir, "rev-parse", "--show-toplevel"], timeout: 10)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !root.isEmpty else { return 0 }
        let realRoot = (root as NSString).resolvingSymlinksInPath, realBoard = (boardDir as NSString).resolvingSymlinksInPath
        guard realBoard.hasPrefix(realRoot) else { return 0 }
        let rel = String(realBoard.dropFirst(realRoot.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = rel.isEmpty ? "" : rel + "/"
        var merged = 0
        for repo in Set(repos) {
            guard let out = run(ghPath(), ["pr", "list", "--repo", repo, "--state", "open", "--limit", "30", "--json", "number,body,files"], timeout: 30),
                  let rows = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [[String: Any]] else { continue }
            for r in rows {
                guard let n = r["number"] as? Int, (r["body"] as? String ?? "").contains("Steerify start: ") else { continue }
                let files = (r["files"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
                guard !files.isEmpty, files.allSatisfy({ prefix.isEmpty || $0.hasPrefix(prefix) }) else { continue }
                if run(ghPath(), ["pr", "merge", String(n), "--repo", repo, "--squash"], timeout: 60) != nil { merged += 1 }
            }
        }
        return merged
    }

    // MARK: tools (GUI apps don't get the shell PATH)

    static func claudePath() -> String? {
        let home = NSHomeDirectory()
        let known = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let k = known.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return k }
        return run("/bin/zsh", ["-lc", "command -v claude"], timeout: 10)?.split(separator: "\n").last.map(String.init)
            .flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
    }
    static func ghPath() -> String { ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/false" }

    /// Runs a command; stdout when it exits 0 within `timeout`, else nil.
    static func run(_ exe: String, _ args: [String], stdin: String? = nil, timeout: TimeInterval) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        let inp = Pipe(); p.standardInput = inp
        guard (try? p.run()) != nil else { return nil }
        if let stdin { inp.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? inp.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(timeout)
        var data = Data()
        let reader = DispatchQueue(label: "cloud-routine-read")
        let done = DispatchSemaphore(value: 0)
        reader.async { data = out.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if p.isRunning { p.terminate(); return nil }
        done.wait()
        return p.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }
}

/// The CLOUD row of the pairing window: one button sets it up; then what is set up (open it on claude.ai / remove).
struct CloudRoutineRow: View {
    let project: Project
    let repo: String?
    let changed: () -> Void
    @State private var config: CloudRoutine.Config?
    @State private var step: CloudRoutine.Step = .idle

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PixelIcon(name: "ship", size: S(22))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: S(12.5), weight: .semibold)).foregroundStyle(failed ? Brand.red : Brand.ink)
                Text(sub).font(.system(size: S(11))).foregroundStyle(Brand.mute).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if case .working = step { ProgressView().controlSize(.small) }
            else if let c = config {
                Button("Routine") { NSWorkspace.shared.open(CloudRoutine.page(c)) }
                Button("Remove") { CloudRoutine.save(nil, project); config = nil; changed() }
            } else {
                Button(failed ? "Try again" : "Set up") { setUp() }.keyboardShortcut(failed ? nil : .init("s", modifiers: .command))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Brand.claude.opacity(config == nil ? 0.10 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.claude.opacity(config == nil ? 0.45 : 0.2)))
        .onAppear { config = CloudRoutine.of(project) }
    }

    private var failed: Bool { if case .failed = step { return true }; return false }
    private var title: String {
        if config != nil { return "Cloud start ready" }
        switch step {
        case .working: return "Setting up the cloud start…"
        case .failed: return "Cloud start not set up"
        case .idle: return "Develop from the phone, Mac off"
        }
    }
    private var sub: String {
        if let c = config { return "▶ In the cloud on the iPhone opens an issue on \(c.repo); Claude Code on the web works on it, its PR comes back." }
        switch step {
        case .working(let s): return s
        case .failed(let why): return why
        case .idle: return "One click: Claude Code makes a routine on \(repo ?? "the repo") that starts when the iPhone opens an issue. Nothing to paste."
        }
    }

    private func setUp() {
        let p = project, repos = CloudRoutine.repos(project, boardRepo: repo)
        step = .working("Starting…")
        Task {
            let r = await Task.detached { await CloudRoutine.setUp(p, repos: repos) { s in step = .working(s) } }.value
            switch r {
            case .success(let c): config = c; step = .idle; changed()
            case .failure(let e): step = .failed(e.why)
            }
        }
    }
}

extension AppModel {
    /// Every project with a cloud start: merge its waiting board-only drafts (CloudRoutine.mergeBoardDrafts).
    func mergeCloudDrafts() {
        for p in projects {
            guard let c = CloudRoutine.of(p) else { continue }
            let dir = p.boardDir
            Task.detached(priority: .utility) {
                let remote = CloudRoutine.run("/usr/bin/git", ["-C", dir, "remote", "get-url", "origin"], timeout: 10)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let repos = [c.repo] + [remote.flatMap(PhonePairing.githubRepo)].compactMap { $0 }
                let n = CloudRoutine.mergeBoardDrafts(boardDir: dir, repos: repos)
                if n > 0 { NSLog("Steerify: merged %d cloud draft(s) for %@", n, p.name) }
            }
        }
    }
}
