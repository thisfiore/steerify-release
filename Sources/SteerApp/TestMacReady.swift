import SwiftUI
import AppKit

// MARK: - Test Mac: does it have everything it needs? (To test: Test Mac, note of 23 Dec)
//
// Shown on the Test Mac's waiting screen and in its settings: a tick or a button per line. Your Mac says which repos it
// has and which tools their files ask for (`TestMacNeed`); the Test Mac tries each one for real, the way a test would:
// git answers for the repo or it does not. Nothing polls: it looks at start, when your Mac connects, after a test, and
// when you come back from another app while something is missing.

/// A repo your Mac may send tests for. Tools are names from a fixed list: a message never says what to run.
struct TestMacNeed: Codable, Equatable {
    var repo: String
    var origin: String
    var tools: [String]

    static let known: [(tool: String, files: [String])] = [
        ("swift", ["Package.swift"]), ("xcodebuild", [".xcodeproj", ".xcworkspace"]), ("node", ["package.json"]), ("pnpm", ["pnpm-lock.yaml"]),
        ("yarn", ["yarn.lock"]), ("bun", ["bun.lock", "bun.lockb"]), ("docker", ["docker-compose.yml", "compose.yaml", "compose.yml"]), ("flutter", ["pubspec.yaml"]),
    ]
    static func tools(in dir: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return known.filter { k in k.files.contains { f in f.hasPrefix(".") ? names.contains { $0.hasSuffix(f) } : names.contains(f) } }.map(\.tool)
    }
    /// What your Mac tells: the repos of its projects that have an origin.
    static func all(_ projects: [Project]) -> [TestMacNeed] {
        var seen = Set<String>(), out: [TestMacNeed] = []
        for r in projects.flatMap(\.repos) where FileManager.default.fileExists(atPath: r.path) {
            guard let o = Git.run(r.path, ["remote", "get-url", "origin"]).map({ TestingBranch.clean($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
                  TestingBranch.safe(o), seen.insert(o).inserted else { continue }
            out.append(.init(repo: r.name, origin: o, tools: tools(in: r.path)))
        }
        return Array(out.prefix(24))
    }
    var wire: [String: Any] { ["repo": repo, "origin": origin, "tools": tools] }
    init(repo: String, origin: String, tools: [String]) { self.repo = repo; self.origin = origin; self.tools = tools }
    init?(wire w: [String: Any]) {
        guard let r = w["repo"] as? String, !r.isEmpty, let o = w["origin"] as? String, o.count <= 400, TestingBranch.safe(o) else { return nil }
        repo = String(r.prefix(60)); origin = o
        tools = (w["tools"] as? [String] ?? []).filter { t in Self.known.contains { $0.tool == t } }
    }
    /// github.com, for https://github.com/me/app.git and git@github.com:me/app.git
    var host: String {
        if let h = URLComponents(string: origin)?.host { return h.lowercased() }
        guard let at = origin.firstIndex(of: "@"), let c = origin[at...].firstIndex(of: ":") else { return "git" }
        return origin[origin.index(after: at)..<c].lowercased()
    }
}

struct TestMacCheckItem: Identifiable, Equatable {
    enum State { case checking, ok, missing }
    var id: String
    var title: String
    var sub: String
    var state: State
    var action = ""
}

@MainActor
final class TestMacReady: ObservableObject {
    static let shared = TestMacReady()
    @Published private(set) var needs: [TestMacNeed] = []
    @Published private(set) var found: [TestMacCheckItem] = []      // git, accounts, tools, Claude Code
    @Published private(set) var checking = false
    /// What your Mac shows about the Test Mac.
    var changed: (() -> Void)?
    private var events = false       // may control System Events, which types and clicks for scripts
    private var locks = false        // macOS asks for the password after the screen saver or the display's sleep
    private var claudeOK: Date?      // it really answered: not asked again for 12 hours, unless you press Check again or a test fails
    private var again = false, observer: NSObjectProtocol?, last = Date.distantPast
    private var file: URL { TestMacStore.dir.appendingPathComponent("needs.json") }

    func start() {
        needs = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([TestMacNeed].self, from: $0) } ?? []
        check()
        guard observer == nil else { return }
        // Back from Terminal or System Settings, where the missing piece was just fixed.
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let r = TestMacReady.shared
                guard TestMac.shared.role == .station, TestMac.shared.running == nil, !r.missing.isEmpty, Date().timeIntervalSince(r.last) > 5 else { return }
                r.check()
            }
        }
    }
    func stop() { observer.map { NSWorkspace.shared.notificationCenter.removeObserver($0) }; observer = nil }
    func told(_ n: [TestMacNeed]) {
        needs = n
        if let d = try? JSONEncoder().encode(n) { try? d.write(to: file, options: .atomic) }
        check()
    }

    /// Every line, in the order a test needs them.
    var items: [TestMacCheckItem] {
        let p = PermissionStore.shared.states
        func perm(_ id: String, _ t: String, _ why: String, _ on: Bool) -> TestMacCheckItem { .init(id: id, title: t, sub: why, state: on ? .ok : .missing, action: "Allow") }
        let t = TestMac.shared
        return (demoItems ?? [
            perm("screen", "Screen Recording", "pictures and films", p[.screen] == .on),
            perm("clicks", "Accessibility", "Claude clicks and types", AXIsProcessTrusted()),
            perm("events", "Automation", "Claude types and drives other apps", events),
            perm("files", "Files", "Desktop, Documents, Downloads", p[.files] == .on),
        ] + found) + [.init(id: "lock", title: "Never locks", sub: t.locked ? "it is locked now" : locks ? "set Require password to Never" : "tests run any time",
                          state: t.locked || locks ? .missing : .ok, action: "Open")]
    }
    var missing: [TestMacCheckItem] { items.filter { $0.state == .missing } }
    private var demoItems: [TestMacCheckItem]?
    func demo(ok: Bool) {
        func i(_ id: String, _ t: String, _ s: String, _ on: Bool = true, _ a: String = "") -> TestMacCheckItem { .init(id: id, title: t, sub: s, state: on ? .ok : .missing, action: a) }
        demoItems = [i("screen", "Screen Recording", "pictures and films"), i("clicks", "Accessibility", "Claude clicks and types"), i("events", "Automation", "Claude types and drives other apps"), i("files", "Files", "Desktop, Documents, Downloads"),
                     i("claude", "Claude Code", "signed in"), i("git", "Git", "gets the code"),
                     i("host:github.com", "GitHub", ok ? "opens tiny-todo, tiny-site" : "not signed in, can't open tiny-todo, tiny-site", ok, "Sign in"),
                     i("tool:node", "Node", ok ? "for tiny-site" : "tiny-site needs it", ok, "Get it")]
        objectWillChange.send()
    }

    func check(fresh: Bool = false) {
        if fresh { claudeOK = nil }
        guard TestMac.shared.role == .station, demoItems == nil else { return }
        guard !checking else { again = true; return }
        checking = true; last = Date()
        let needs = needs, stand = TestMacStore.testDir == nil ? nil : ProcessInfo.processInfo.environment["STEERIFY_TESTMAC_CLAUDE"]
        let known = claudeOK.map { Date().timeIntervalSince($0) < 12 * 3600 } ?? false
        Task {
            if !CommandLine.arguments.contains("--background") { await PermissionStore.shared.refresh() }
            let c = Task.detached(priority: .utility) { Self.claude(stand, known: known) }
            let f = await Task.detached(priority: .utility) { Self.look(needs, claude: await c.value) }.value
            if f.first?.state == .ok { if !known { claudeOK = Date() } } else { claudeOK = nil }
            if !CommandLine.arguments.contains("--background") { events = await Self.systemEvents(ask: false) }
            locks = await Task.detached(priority: .utility) { () -> Bool in
                let l = Self.run("/usr/sbin/sysadminctl", ["-screenLock", "status"], 10).out.lowercased()
                return l.contains("screenlock") && !l.contains("is off")
            }.value
            found = f; checking = false
            changed?()
            if again { again = false; check() }
        }
    }

    // MARK: Looking (off the main thread)

    nonisolated private static func look(_ needs: [TestMacNeed], claude: TestMacCheckItem) -> [TestMacCheckItem] {
        var out: [TestMacCheckItem] = []
        out.append(claude)
        // Asking /usr/bin/git without Apple's tools opens a window: ask where they are first.
        let dev = run("/usr/bin/xcode-select", ["-p"], 10)
        let git = dev.ok && run("/usr/bin/git", ["--version"], 10).ok
        out.append(.init(id: "git", title: "Git", sub: git ? "gets the code" : "Apple's command line tools are missing", state: git ? .ok : .missing, action: "Install"))
        if git {
            let answers = Answers()
            DispatchQueue.concurrentPerform(iterations: needs.count) { i in
                answers.set(i, run("/usr/bin/git", ["ls-remote", "--quiet", "--", needs[i].origin, "HEAD"], 25))
            }
            for h in Set(needs.map(\.host)).sorted() {
                let mine = needs.indices.filter { needs[$0].host == h }, bad = mine.filter { !answers.get($0).ok }
                let name = h == "github.com" ? "GitHub" : h == "gitlab.com" ? "GitLab" : h
                let sub = bad.isEmpty ? "opens " + list(mine.map { needs[$0].repo }) : why(answers.get(bad[0]).out) + ", can't open " + list(bad.map { needs[$0].repo })
                let offline = bad.contains { why(answers.get($0).out) == "no connection" }
                out.append(.init(id: "host:" + h, title: name, sub: sub, state: bad.isEmpty ? .ok : .missing,
                                 action: offline || h != "github.com" ? "Check again" : FileManager.default.isExecutableFile(atPath: CloudRoutine.ghPath()) && CloudRoutine.ghPath() != "/usr/bin/false" ? "Sign in" : "Get gh"))
            }
        }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        for (tool, _) in TestMacNeed.known {
            let who = needs.filter { $0.tools.contains(tool) }.map(\.repo)
            guard !who.isEmpty else { continue }
            let ok: Bool
            switch tool {
            case "swift": ok = dev.ok && run("/usr/bin/xcrun", ["--find", "swift"], 15).ok
            case "xcodebuild": ok = dev.ok && run("/usr/bin/xcodebuild", ["-version"], 20).ok      // fails with the command line tools alone
            default: ok = run(shell, ["-l", "-c", "command -v " + tool], 15).ok                    // the shell a test runs in
            }
            out.append(.init(id: "tool:" + tool, title: title(tool), sub: ok ? "for " + list(who) : list(who) + (who.count == 1 ? " needs it" : " need it"), state: ok ? .ok : .missing,
                             action: tool == "swift" ? "Install" : "Get it"))
        }
        return out
    }
    /// Claude Code, asked one word for real: `claude auth status` says "signed in" for a login that has run out (first test on
    /// the mac-mini, 23 Dec), and then every test there fails. `known` = it answered lately.
    nonisolated private static func claude(_ stand: String?, known: Bool) -> TestMacCheckItem {
        func item(_ s: String, _ ok: Bool, _ a: String = "") -> TestMacCheckItem { .init(id: "claude", title: "Claude Code", sub: s, state: ok ? .ok : .missing, action: a) }
        guard let c = stand ?? CloudRoutine.claudePath() else { return item("not installed", false, "Get it") }
        if known { return item("signed in", true) }
        let r = run(ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", ["-l", "-c", "cd /tmp && exec \"$0\" \"$@\"", c, "-p", "--model", "haiku", "Reply with the word ok, nothing else."], 60, clean: true)
        if r.ok { return item("signed in, it answers", true) }
        let s = claudeSays(r.out)
        return item(s, false, s.contains("sign") ? "Sign in" : "Check again")
    }
    nonisolated static func claudeSays(_ out: String) -> String {
        let s = out.lowercased()
        if s.contains("time limit") || s.contains("expired") { return "the sign-in has run out" }
        if s.contains("authenticat") || s.contains("log in") || s.contains("login") || s.contains("api key") { return "not signed in" }
        if s.contains("limit") { return "usage limit reached" }
        return "no answer" + (out.isEmpty ? "" : ": " + out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }
    nonisolated static func title(_ tool: String) -> String { ["swift": "Swift", "xcodebuild": "Xcode", "node": "Node", "docker": "Docker", "bun": "Bun", "flutter": "Flutter"][tool] ?? tool }
    nonisolated private static func list(_ a: [String]) -> String { a.count <= 3 ? a.joined(separator: ", ") : a.prefix(2).joined(separator: ", ") + " and \(a.count - 2) more" }
    /// git's answer, in words.
    nonisolated static func why(_ out: String) -> String {
        let s = out.lowercased()
        if s.contains("could not resolve host") || s.contains("timed out") || s.contains("could not connect") || s.contains("couldn't connect") || s.contains("network is") { return "no connection" }
        if s.contains("does not appear to be a git") || s.contains("does not exist") { return "no such repo" }
        if s.contains("not found") || s.contains("403") || s.contains("denied to") { return "this account has no access" }
        return "not signed in"
    }

    private final class Answers: @unchecked Sendable {
        private var a: [Int: (ok: Bool, out: String)] = [:]
        private let lock = NSLock()
        func set(_ i: Int, _ v: (ok: Bool, out: String)) { lock.withLock { a[i] = v } }
        func get(_ i: Int) -> (ok: Bool, out: String) { lock.withLock { a[i] ?? (false, "") } }
    }
    /// Exit status and what it said, never longer than `limit` seconds. Same rules as a test's git: nobody is there to type a password.
    nonisolated private static func run(_ exe: String, _ args: [String], _ limit: TimeInterval, clean: Bool = false) -> (ok: Bool, out: String) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("steerify-ready-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let fh = try? FileHandle(forWritingTo: tmp) else { return (false, "") }
        defer { try? fh.close() }
        let p = Process(), done = DispatchSemaphore(value: 0)
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        // `clean`: as a test's Claude starts, with nothing of Steerify's own or of a Claude session around it.
        p.environment = ProcessInfo.processInfo.environment.filter { !clean || !($0.key.hasPrefix("STEERIFY_") || $0.key.hasPrefix("CLAUDE")) }.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes"]) { _, n in n }
        p.standardOutput = fh; p.standardError = fh; p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return (false, "") }
        guard done.wait(timeout: .now() + limit) == .success else { p.terminate(); return (false, "timed out") }
        return (p.terminationStatus == 0, (try? String(contentsOf: tmp, encoding: .utf8)) ?? "")
    }

    /// A test that types through System Events stops on macOS's question until somebody answers (first run on the mac-mini:
    /// two minutes lost). Asked here, before any test.
    private static func systemEvents(ask: Bool) async -> Bool {
        let id = "com.apple.systemevents"
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let c = NSWorkspace.OpenConfiguration(); c.activates = false; c.addsToRecentItems = false      // it has no window; not running = no answer
            _ = try? await NSWorkspace.shared.openApplication(at: u, configuration: c)
        }
        return await Task.detached(priority: .utility) {
            let t = NSAppleEventDescriptor(bundleIdentifier: id)
            return AEDeterminePermissionToAutomateTarget(t.aeDesc, typeWildCard, typeWildCard, ask) == noErr
        }.value
    }

    // MARK: Fixing: one button per line

    func fix(_ i: TestMacCheckItem) {
        func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
        if i.action == "Check again" { return check(fresh: true) }
        switch i.id {
        case "screen": Task { await Permission.screen.request(); check() }
        case "files": Task { await Permission.files.request(); check() }
        case "events":
            Task {
                // The first time macOS asks; once refused, only System Settings can change it.
                if !(await Self.systemEvents(ask: true)) { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") }
                check()
            }
        case "clicks": _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        case "lock": open("x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension")
        case "claude":
            if i.action == "Get it" { open("https://code.claude.com/docs/en/setup") }
            else if let c = CloudRoutine.claudePath() { terminal("claude-sign-in", "'\(c)' auth login") }
        case "git", "tool:swift": _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["--install"])
        case "host:github.com":
            if i.action == "Get gh" { open("https://github.com/cli/cli/releases/latest") }      // the .pkg: no Homebrew needed
            else { let gh = CloudRoutine.ghPath(); terminal("github-sign-in", "'\(gh)' auth login --hostname github.com --git-protocol https --web && '\(gh)' auth setup-git") }
        case "tool:xcodebuild": open("macappstore://apps.apple.com/app/id497799835")
        default:
            let pages = ["node": "https://nodejs.org/en/download", "pnpm": "https://pnpm.io/installation", "yarn": "https://yarnpkg.com/getting-started/install", "bun": "https://bun.sh",
                         "docker": "https://www.docker.com/products/docker-desktop/", "flutter": "https://docs.flutter.dev/get-started/install/macos"]
            if let p = pages[String(i.id.dropFirst(5))] { open(p) }
        }
    }
    /// A sign-in asks things, so it runs in Terminal, where you can answer.
    private func terminal(_ name: String, _ command: String) {
        let f = TestMacStore.dir.appendingPathComponent(name + ".command")
        try? "#!/bin/zsh\nclear\n\(command) && echo && echo 'Done: go back to Steerify.'\n".write(to: f, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.path)
        NSWorkspace.shared.open(f)
    }
}

/// The list itself, the same on the waiting screen and in Settings.
struct TestMacReadyList: View {
    @ObservedObject private var r = TestMacReady.shared
    @ObservedObject private var t = TestMac.shared
    @ObservedObject private var perms = PermissionStore.shared
    var body: some View {
        let items = r.items, n = items.filter { $0.state == .missing }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text((n > 0 ? "\(n) missing" : r.checking ? "Checking" : "Ready to test").uppercased()).font(Brand.label(8)).tracking(0.8)
                    .foregroundStyle(n > 0 ? Brand.amber : r.checking ? Brand.mute : Brand.green)
                Spacer()
                Button(r.checking ? "Checking…" : "Check again") { r.check(fresh: true) }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(r.checking ? Brand.mute : Brand.amber).pointerStyle(.link).disabled(r.checking)
            }.padding(.bottom, 8)
            ForEach(items) { i in
                HStack(spacing: 9) {
                    Text(i.state == .ok ? "✓" : "!").font(.system(size: 13, weight: .bold)).foregroundStyle(i.state == .ok ? Brand.green : Brand.amber).frame(width: 12)
                    Text(i.title).font(.system(size: 12.5)).foregroundStyle(Brand.ink).fixedSize()
                    Text(i.sub).font(.system(size: 11)).foregroundStyle(Brand.mute).lineLimit(2)
                    Spacer(minLength: 6)
                    if i.state == .missing { Button(i.action) { r.fix(i) }.buttonStyle(CardButton()).fixedSize() }
                }
                .frame(minHeight: 32)
                .overlay(alignment: .top) { Rectangle().fill(Brand.line).frame(height: 1) }
            }
            if r.needs.isEmpty, t.running == nil, !CommandLine.arguments.contains("--testmac-demo") {
                Text("Your projects are checked when your Mac connects.").font(.system(size: 11)).foregroundStyle(Brand.mute).padding(.top, 8)
            }
        }
    }
}
