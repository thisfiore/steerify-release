import SwiftUI
import AppKit

/// One base process of a project (steerify.json → "processes"): a dev server, a watcher, a worker.
/// `{"name": "web", "repo": "steer-app", "command": "npm run dev", "autostart": true}`
struct ProcessSpec: Codable, Hashable, Identifiable {
    var id: String { name }
    var name: String
    var repo: String?
    var command: String
    var autostart: Bool?
    /// The port it must serve on. Optional: else read from the command, the logs, or the project's local address.
    var port: Int?

    /// The port the command names: `--port 3000`, `-p 3000`, `PORT=3000`, `${SITE_PORT:-18780}`, `http.server 8000`.
    var commandPort: Int? {
        let pats = [#"\$\{\w*PORT\w*:-(\d{2,5})\}"#, #"\bPORT=(\d{2,5})\b"#, #"--port[= ](\d{2,5})\b"#,
                    #"(?:^|\s)-p\s+(\d{2,5})\b"#, #"http\.server\s+(\d{2,5})\b"#]
        for pat in pats { if let n = ProcessSpec.firstNumber(pat, in: command) { return n } }
        return nil
    }

    /// The port a log says was taken: Vite / Next "Port 3000 is in use", Strapi "port 1337 is already used",
    /// Node "EADDRINUSE: address already in use :::1337". The last one printed wins.
    static func conflictPort(in log: String) -> Int? {
        let pats = [#"(?i)port\s+:?(\d{2,5})\s+is\s+(?:already\s+)?(?:in\s+use|used)"#,
                    #"EADDRINUSE[^\n]*?:(\d{2,5})\b"#, #"(?i)address already in use[^\n]*?:(\d{2,5})\b"#]
        var best: (at: Int, n: Int)?
        for pat in pats {
            guard let re = try? NSRegularExpression(pattern: pat) else { continue }
            let ns = log as NSString
            for m in re.matches(in: log, range: NSRange(location: 0, length: ns.length)) {
                if let n = Int(ns.substring(with: m.range(at: 1))), best == nil || m.range.location > best!.at { best = (m.range.location, n) }
            }
        }
        return best?.n
    }

    static func firstNumber(_ pat: String, in s: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: pat),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        return Int((s as NSString).substring(with: m.range(at: 1)))
    }
}

/// Who holds a port: another program (a dev server left over from a terminal) or another process shell.
struct PortHolder: Equatable {
    let pid: Int32
    let name: String
    let dir: String?
    var owner: String?   // the process shell it belongs to, when it is one of ours
    var label: String {
        if let owner { return "‘\(owner)’" }
        let folder = dir.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }
        return folder.map { "\(name) (\($0))" } ?? name
    }
}

/// A process against its port (request r261209-174811: a server running on another port, or not at all, said nothing).
struct PortState: Equatable {
    var want: Int?            // the port it must serve on
    var listening: [Int]      // the ports its process tree listens on now
    var holder: PortHolder?   // who else holds `want`
    var running: Bool
    var crashed = false       // its log says the port was taken and it serves nothing (nodemon waits on)

    /// One short line on what is wrong; nil = fine.
    var problem: String? {
        guard let w = want else { return nil }
        if let h = holder { return running && !listening.isEmpty ? ":\(w) taken by \(h.label) · on :\(listening[0])" : ":\(w) taken by \(h.label)" }
        guard running else { return nil }
        if !listening.isEmpty && !listening.contains(w) { return "on :" + listening.map(String.init).joined(separator: ", :") + ", not :\(w)" }
        if crashed && listening.isEmpty { return "not serving :\(w)" }
        return nil
    }
    /// ":3000" when it serves where it should.
    var okPort: Int? { problem == nil && running ? (listening.contains(want ?? -1) ? want : listening.first) : nil }
}

/// The process shells, pinned at the bottom of the sessions panel. Kept apart from the Claude sessions:
/// they are not saved / restored as sessions, never ranked by board tab, and survive switching project.
@MainActor
final class ProcessHub: ObservableObject {
    static let shared = ProcessHub()

    /// "<project>/<name>" → its shell (also once it exited: the logs stay readable).
    @Published private(set) var shells: [String: TerminalSession] = [:]
    /// "<project>/<name>" → the last exit code.
    @Published private(set) var exits: [String: Int32] = [:]
    /// Per project: the process whose terminal is shown instead of the selected session (nil = the session).
    @Published var shown: [String: String] = [:]
    private var autostarted: Set<String> = []

    private func key(_ p: Project, _ name: String) -> String { p.id + "/" + name }
    func shell(_ p: Project, _ name: String) -> TerminalSession? { shells[key(p, name)] }
    func isRunning(_ p: Project, _ name: String) -> Bool { shell(p, name)?.running == true }
    func exitCode(_ p: Project, _ name: String) -> Int32? { exits[key(p, name)] }
    func shownShell(_ p: Project) -> TerminalSession? { shown[p.id].flatMap { shell(p, $0) } }

    /// Choice pt-start: the autostart processes start when their project opens (once per app run).
    /// Test copies (--background) never start the processes unless asked (`--processes`): ports would clash with yours.
    func autostart(_ p: Project, force: Bool = false) {
        guard force || !CommandLine.arguments.contains("--background"), !autostarted.contains(p.id) else { return }
        autostarted.insert(p.id)
        for spec in p.processes where spec.autostart == true && !isRunning(p, spec.name) { start(spec, in: p) }
    }

    func start(_ spec: ProcessSpec, in p: Project) {
        guard let repo = spec.repo.flatMap({ p.resolveRepo($0) }) ?? p.repos.first else { return }
        let k = key(p, spec.name)
        let s = TerminalSession(project: p, repo: repo, kind: .shell)
        s.title = spec.name
        s.shellCommand = spec.command
        s.onExit = { [weak self] code in Task { @MainActor in self?.exits[k] = code; self?.objectWillChange.send() } }
        exits[k] = nil
        shells[k] = s
        _ = s.view   // the view starts the process
    }

    /// Ctrl-C first (the whole foreground group: npm and the server it spawned), then a hard stop.
    func stop(_ spec: ProcessSpec, in p: Project, then: (() -> Void)? = nil) {
        guard let s = shell(p, spec.name), s.running else { then?(); return }
        s.view.send(txt: "\u{03}")
        var waited = 0.0
        func check() {
            if !s.running || waited >= 3 {
                if s.running { s.terminate() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { then?() }
                return
            }
            waited += 0.2
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: check)
        }
        check()
    }

    func restart(_ spec: ProcessSpec, in p: Project) {
        stop(spec, in: p) { [weak self] in
            self?.start(spec, in: p)
            if self?.shown[p.id] == spec.name { self?.objectWillChange.send() }
        }
    }

    /// The process (and its project) a shell belongs to, if it is a process shell.
    func spec(of s: TerminalSession, in p: Project) -> ProcessSpec? {
        p.processes.first { shell(p, $0.name)?.id == s.id }
    }

    // MARK: Ports (request r261209-174811)

    /// "<project>/<name>" → where it stands against its port. Checked every 4 s for the projects on screen.
    @Published private(set) var ports: [String: PortState] = [:]
    /// "<project>/<name>" → freeing its port now.
    @Published private(set) var freeing: Set<String> = []
    /// "<project>/<name>" → why freeing failed.
    @Published private(set) var freeError: [String: String] = [:]
    private var watched: [String: Project] = [:]
    private var portTimer: Timer?
    private var checking = false
    private static let learnedKey = "processPorts"
    /// Ports read from a log ("Port 3000 is in use"), kept across launches: what it wanted, once it had to move.
    private var learned: [String: Int] = (Prefs.store.dictionary(forKey: ProcessHub.learnedKey) as? [String: Int]) ?? [:]

    func portState(_ p: Project, _ name: String) -> PortState? { ports[key(p, name)] }
    func isFreeing(_ p: Project, _ name: String) -> Bool { freeing.contains(key(p, name)) }

    /// The processes block is on screen: keep its ports checked.
    func watch(_ p: Project) {
        watched[p.id] = p
        if portTimer == nil {
            portTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in Task { @MainActor in ProcessHub.shared.checkPorts() } }
        }
        // Not inside the project switch: a beat later (the switch stays instant).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.checkPorts() }
    }

    /// The port it must serve on: steerify.json's `port`, the command, what its log said it wanted, the project's local address.
    func wantedPort(_ spec: ProcessSpec, in p: Project) -> Int? {
        spec.port ?? spec.commandPort ?? learned[key(p, spec.name)] ?? envPort(spec, p)
    }

    /// The local address of the repo's area (`http://localhost:3000`), for the first process of that repo only:
    /// a worker beside the server serves nothing.
    private func envPort(_ spec: ProcessSpec, _ p: Project) -> Int? {
        func repo(_ s: ProcessSpec) -> Repo? { s.repo.flatMap { p.resolveRepo($0) } ?? p.repos.first }
        guard let r = repo(spec), p.processes.first(where: { repo($0)?.path == r.path })?.name == spec.name else { return nil }
        for e in p.environments where e.area.map({ r.areas.contains($0) }) == true {
            guard let u = URL(string: e.url), let h = u.host, ["localhost", "127.0.0.1", "0.0.0.0"].contains(h), let n = u.port else { continue }
            return n
        }
        return nil
    }

    /// The last lines a process printed (no selection: the user may be reading it).
    private static func logTail(_ s: TerminalSession) -> String {
        (s.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 120))?.rows.map(\.text) ?? []).suffix(120).joined(separator: "\n")
    }

    func checkPorts() {
        guard !checking else { return }
        struct Job { let k: String; let pid: String; let name: String; let want: Int?; let root: Int32; let running: Bool; let conflict: Bool }
        var jobs: [Job] = []
        for p in watched.values {
            for spec in p.processes {
                let k = key(p, spec.name)
                let s = shells[k]
                var conflict = false
                if let s, s.running || exits[k] != nil, let n = ProcessSpec.conflictPort(in: Self.logTail(s)) {
                    conflict = true
                    if spec.port == nil, spec.commandPort == nil, learned[k] != n {
                        learned[k] = n
                        Prefs.store.set(learned, forKey: Self.learnedKey)
                    }
                }
                let running = s?.running == true
                jobs.append(Job(k: k, pid: p.id, name: spec.name, want: wantedPort(spec, in: p),
                                root: running ? (s?.view.process?.shellPid ?? 0) : 0, running: running, conflict: conflict))
            }
        }
        guard !jobs.isEmpty else { return }
        checking = true
        DispatchQueue.global(qos: .utility).async {
            let listen = PortScan.listeners()
            let kids = PortScan.children()
            let trees: [String: Set<Int32>] = Dictionary(uniqueKeysWithValues: jobs.map { ($0.k, PortScan.tree($0.root, kids)) })
            var out: [String: PortState] = [:]
            for j in jobs {
                let mine = trees[j.k] ?? []
                let ports = listen.filter { mine.contains($0.value.pid) }.map(\.key).sorted()
                var holder: PortHolder?
                if let w = j.want, let h = listen[w], !mine.contains(h.pid) {
                    let owner = jobs.first { $0.k != j.k && $0.pid == j.pid && (trees[$0.k]?.contains(h.pid) ?? false) }?.name
                    holder = PortHolder(pid: h.pid, name: h.name, dir: PortScan.cwd(h.pid), owner: owner)
                }
                out[j.k] = PortState(want: j.want, listening: ports, holder: holder, running: j.running, crashed: j.conflict)
            }
            DispatchQueue.main.async {
                let hub = ProcessHub.shared
                hub.checking = false
                if hub.ports != out { hub.ports = out }
            }
        }
    }

    /// Stops whoever holds the process's port, then (re)starts the process on it.
    func freePort(_ spec: ProcessSpec, in p: Project) {
        let k = key(p, spec.name)
        guard let st = ports[k], let want = st.want, let h = st.holder, !freeing.contains(k) else { return }
        freeing.insert(k)
        freeError[k] = nil
        let restartOurs = { [weak self] in
            guard let self else { return }
            self.freeing.remove(k)
            if self.isRunning(p, spec.name) { self.restart(spec, in: p) } else { self.start(spec, in: p) }
            self.shown[p.id] = spec.name
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.checkPorts() }
        }
        if let owner = h.owner, let other = p.processes.first(where: { $0.name == owner }) {
            stop(other, in: p) { restartOurs() }   // one of ours: stop it the gentle way
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = PortScan.stop(pid: h.pid, port: want)
            DispatchQueue.main.async {
                guard let self else { return }
                if ok { restartOurs() } else {
                    self.freeing.remove(k)
                    self.freeError[k] = "Couldn't stop \(h.name) (pid \(h.pid))"
                    self.checkPorts()
                }
            }
        }
    }
}

/// Who listens on which port, and the process trees (lsof / ps, off the main thread).
enum PortScan {
    static func run(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// port → (pid, command) of every TCP listener of this user.
    static func listeners() -> [Int: (pid: Int32, name: String)] {
        var res: [Int: (pid: Int32, name: String)] = [:]
        var pid: Int32 = 0, name = ""
        for line in run("/usr/sbin/lsof", ["-nP", "+c", "0", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]).split(separator: "\n") {
            guard let f = line.first else { continue }
            let v = String(line.dropFirst())
            switch f {
            case "p": pid = Int32(v) ?? 0
            case "c": name = v
            case "n": if let c = v.lastIndex(of: ":"), let port = Int(v[v.index(after: c)...]), res[port] == nil { res[port] = (pid, name) }
            default: break
            }
        }
        return res
    }

    /// ppid → its children.
    static func children() -> [Int32: [Int32]] {
        var res: [Int32: [Int32]] = [:]
        for line in run("/bin/ps", ["-A", "-o", "pid=,ppid="]).split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count == 2, let pid = Int32(parts[0]), let pp = Int32(parts[1]) else { continue }
            res[pp, default: []].append(pid)
        }
        return res
    }

    static func tree(_ root: Int32, _ kids: [Int32: [Int32]]) -> Set<Int32> {
        guard root > 0 else { return [] }
        var all: Set<Int32> = [root], todo = [root]
        while let p = todo.popLast() { for c in kids[p] ?? [] where all.insert(c).inserted { todo.append(c) } }
        return all
    }

    static func cwd(_ pid: Int32) -> String? {
        run("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"]).split(separator: "\n")
            .first { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
    }

    static func holds(_ port: Int) -> Bool {
        !run("/usr/sbin/lsof", ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// SIGTERM, up to 3 s for the port to free, then SIGKILL. false = it is still held.
    static func stop(pid: Int32, port: Int) -> Bool {
        if kill(pid, SIGTERM) != 0 && errno != ESRCH { return false }
        for _ in 0..<15 { if !holds(port) { return true }; usleep(200_000) }
        kill(pid, SIGKILL)
        for _ in 0..<10 { if !holds(port) { return true }; usleep(200_000) }
        return false
    }
}

/// The PROCESSES block at the bottom of the sessions column. Folds to one line (header + a dot per process) with the
/// chevron, remembered across launches; `compact` (the terminal drawer is open) shows one line of chips instead of the
/// two-line rows, so the terminal keeps the room (request r261204-181207).
struct ProcessesSection: View {
    @ObservedObject var hub = ProcessHub.shared
    let project: Project
    var compact = false
    @AppStorage("processesFolded", store: Prefs.store) private var folded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Rectangle().fill(Brand.line).frame(height: 1).padding(.bottom, 4)
                .onAppear { hub.watch(project) }
                .onChange(of: project.processes) { _, _ in hub.watch(project) }
                .onChange(of: project.environments) { _, _ in hub.watch(project) }
            if folded {
                header
            } else if compact {
                HStack(spacing: 6) {
                    header.fixedSize()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) { ForEach(project.processes) { spec in ProcessChip(spec: spec, project: project) } }
                    }
                }
            } else {
                header
                ForEach(project.processes) { spec in ProcessRow(spec: spec, project: project) }
            }
        }
    }

    /// "› PROCESSES ●●○": tap folds / unfolds the block.
    private var header: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { folded.toggle() } } label: {
            HStack(spacing: 5) {
                Image(systemName: folded ? "chevron.right" : "chevron.down").font(.system(size: S(7), weight: .bold))
                Text("PROCESSES").font(Brand.label(9)).tracking(0.8)
                if folded {
                    HStack(spacing: 3) { ForEach(project.processes) { spec in ProcessStateDot(spec: spec, project: project) } }
                }
            }
            .foregroundStyle(Brand.mute).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(folded ? "Show the processes" : "Fold the processes")
    }
}

/// One process as a small chip (dot + name), for the compact line: tap shows its logs, or starts it when it never ran.
struct ProcessChip: View {
    @ObservedObject var hub = ProcessHub.shared
    let spec: ProcessSpec
    let project: Project
    @State private var hover = false

    var body: some View {
        let shell = hub.shell(project, spec.name)
        let selected = hub.shown[project.id] == spec.name
        HStack(spacing: 4) {
            ProcessStateDot(spec: spec, project: project)
            Text(spec.name).font(.system(size: S(10.5), weight: .medium)).lineLimit(1)
            if shell == nil { Image(systemName: "play.fill").font(.system(size: S(7))).foregroundStyle(Brand.mute) }
        }
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Capsule().fill(selected ? Color(nsColor: Theme.terminalBg) : hover ? Color.white.opacity(0.06) : Color.white.opacity(0.03)))
        .overlay(Capsule().strokeBorder(selected ? Brand.line : .clear, lineWidth: 1))
        .foregroundStyle(selected ? Brand.cream : Brand.cream.opacity(0.8))
        .contentShape(Capsule())
        .onHover { hover = $0 }
        .onTapGesture {
            if shell == nil { hub.start(spec, in: project) }
            hub.shown[project.id] = spec.name
        }
        .contextMenu { ProcessMenu(spec: spec, project: project) }
        .help(hub.portState(project, spec.name)?.problem.map { "⚠ " + $0 + " · right-click to free it" }
              ?? (shell == nil ? "\(spec.command) · not started: click to start" : "\(spec.command) · show its logs"))
    }
}

/// Right-click on a process: the same actions as its buttons.
struct ProcessMenu: View {
    @ObservedObject var hub = ProcessHub.shared
    let spec: ProcessSpec
    let project: Project
    var body: some View {
        if hub.isRunning(project, spec.name) {
            Button("Restart") { hub.restart(spec, in: project) }
            Button("Stop") { hub.stop(spec, in: project) }
        } else {
            Button("Start") { hub.start(spec, in: project); hub.shown[project.id] = spec.name }
        }
        if let st = hub.portState(project, spec.name), let w = st.want, let h = st.holder {
            Divider()
            Button(String("Free :\(w) (stop \(h.label), pid \(h.pid))")) { hub.freePort(spec, in: project) }
        }
    }
}

/// Restart / stop / start, and "Free :3000" when another program holds the port. For the open process terminal.
struct ProcessControls: View {
    @ObservedObject var hub = ProcessHub.shared
    let spec: ProcessSpec
    let project: Project

    var body: some View {
        let running = hub.isRunning(project, spec.name)
        let st = hub.portState(project, spec.name)
        HStack(spacing: S(8)) {
            if hub.freeError[project.id + "/" + spec.name] ?? st?.problem != nil {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: S(11))).foregroundStyle(Brand.amber)
            } else if let n = st?.okPort {
                Text(verbatim: ":\(n)").font(.system(size: S(11), design: .monospaced)).foregroundStyle(Brand.green)
            } else {
                Text(running ? "running" : hub.exitCode(project, spec.name).map { $0 == 0 ? "stopped" : "exited \($0)" } ?? "not started")
                    .font(.system(size: S(11))).foregroundStyle(running ? Brand.green : Brand.mute)
            }
            if running {
                labelButton("arrow.clockwise", "Restart") { hub.restart(spec, in: project) }
                labelButton("stop.fill", "Stop") { hub.stop(spec, in: project) }
            } else {
                labelButton("play.fill", "Start") { hub.start(spec, in: project); hub.shown[project.id] = spec.name }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func labelButton(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: S(11), weight: .medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.06))).overlay(Capsule().stroke(Brand.line2))
        }
        .buttonStyle(SteerButton()).foregroundStyle(Brand.cream).fixedSize()
    }
}

/// Under the open process's header: what is wrong with its port, in full, and the fix.
struct ProcessPortBanner: View {
    @ObservedObject var hub = ProcessHub.shared
    let spec: ProcessSpec
    let project: Project
    var body: some View {
        let st = hub.portState(project, spec.name)
        if let line = hub.freeError[project.id + "/" + spec.name] ?? st?.problem {
            HStack(spacing: S(8)) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: S(11)))
                Text(verbatim: line + (st?.holder.map { " · pid \($0.pid)" } ?? "")).font(.system(size: S(11.5), weight: .medium))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let st, let w = st.want, let h = st.holder {
                    FreePortButton(port: w, busy: hub.isFreeing(project, spec.name)) { hub.freePort(spec, in: project) }
                        .help("Stop \(h.label) (pid \(h.pid)) and start \(spec.name) on :\(w)")
                } else if st?.running == true {
                    Text("Restart to take it back").font(.system(size: S(10.5))).foregroundStyle(Brand.mute)
                }
            }
            .foregroundStyle(Brand.amber)
            .padding(.horizontal, S(12)).padding(.vertical, S(6))
            .background(Brand.amber.opacity(0.10))
            .overlay(alignment: .bottom) { Rectangle().fill(Brand.amber.opacity(0.35)).frame(height: 1) }
        }
    }
}

/// "Free :3000": amber, the one fix for a taken port.
struct FreePortButton: View {
    let port: Int
    var busy = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: "bolt.fill").font(.system(size: S(8))) }
                Text(verbatim: busy ? "Freeing :\(port)…" : "Free :\(port)").font(.system(size: S(10.5), weight: .semibold))
            }
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Brand.amber.opacity(0.16))).overlay(Capsule().stroke(Brand.amber.opacity(0.6)))
            .foregroundStyle(Brand.amber)
        }
        .buttonStyle(SteerButton()).disabled(busy).fixedSize()
    }
}

/// The state dot of a process, whether or not it was ever started.
struct ProcessStateDot: View {
    @ObservedObject var hub = ProcessHub.shared
    let spec: ProcessSpec
    let project: Project
    var body: some View {
        if hub.portState(project, spec.name)?.problem != nil { Circle().fill(Brand.amber).frame(width: 7, height: 7) }
        else if let shell = hub.shell(project, spec.name) { ProcessDot(session: shell, exit: hub.exitCode(project, spec.name)) }
        else { Circle().strokeBorder(Brand.mute, lineWidth: 1).frame(width: 7, height: 7) }
    }
}

struct ProcessRow: View {
    @ObservedObject var hub = ProcessHub.shared
    let spec: ProcessSpec
    let project: Project
    @State private var hover = false

    var body: some View {
        let shell = hub.shell(project, spec.name)
        let selected = hub.shown[project.id] == spec.name
        let st = hub.portState(project, spec.name)
        let problem = hub.freeError[project.id + "/" + spec.name] ?? st?.problem
        HStack(spacing: 6) {
            ProcessStateDot(spec: spec, project: project)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(spec.name).font(.system(size: S(11.5), weight: .medium)).lineLimit(1)
                    if let n = st?.okPort { Text(verbatim: ":\(n)").font(.system(size: S(9.5), design: .monospaced)).foregroundStyle(Brand.mute) }
                }
                if let problem {
                    // The notice the request asked for: the port is taken, or it moved / stopped serving.
                    Text("⚠ " + problem).font(.system(size: S(9.5), weight: .medium)).foregroundStyle(Brand.amber).lineLimit(1).truncationMode(.middle)
                } else {
                    Text(spec.command).font(.system(size: S(9.5), design: .monospaced)).foregroundStyle(Brand.mute).lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            if let st, let w = st.want, let h = st.holder {
                FreePortButton(port: w, busy: hub.isFreeing(project, spec.name)) { hub.freePort(spec, in: project) }
                    .help("Stop \(h.label) (pid \(h.pid)) and start \(spec.name) on :\(w)")
            }
            if hub.isRunning(project, spec.name) {
                iconButton("arrow.clockwise", "Restart") { hub.restart(spec, in: project) }
                iconButton("stop.fill", "Stop") { hub.stop(spec, in: project) }
            } else {
                iconButton("play.fill", "Start") { hub.start(spec, in: project); hub.shown[project.id] = spec.name }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color(nsColor: Theme.terminalBg) : hover ? Color.white.opacity(0.04) : .clear))
        .foregroundStyle(selected ? Brand.cream : Brand.cream.opacity(0.8))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if shell != nil { hub.shown[project.id] = spec.name } }
        .contextMenu { ProcessMenu(spec: spec, project: project) }
        .help(shell == nil ? "Not started: ▶ to start" : "Show its logs")
    }

    private func iconButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: S(9))) }
            .buttonStyle(SteerButton()).foregroundStyle(Brand.mute).help(help)
    }
}

/// Green = running, grey = stopped, red = it exited with an error.
struct ProcessDot: View {
    @ObservedObject var session: TerminalSession
    let exit: Int32?
    var body: some View {
        let c: Color = session.running ? Brand.green : (exit ?? 0) != 0 ? Brand.red : Brand.mute
        Circle().fill(c).frame(width: 7, height: 7)
    }
}
