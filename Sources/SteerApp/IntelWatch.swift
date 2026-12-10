import Foundation
import AppKit
import Darwin

// MARK: - Intel tools in Steerify's terminals (request r261208-171220, "Again")
//
// macOS 26 shows "Support Ending for Intel-Based Apps: this version of Steerify includes a component…" whenever an
// Intel program runs under Rosetta *on Steerify's behalf*. The bundle is Apple Silicon only (bundle.sh stops on any
// x86_64 slice), so the component is never ours: it is a tool started in one of the terminals (an Intel Node left by
// nvm, a Python from uv, Intel Homebrew in /usr/local…). macOS names the app that hosts the terminal, not the tool.
// So Steerify names it: every minute it looks for Rosetta processes it is responsible for and says which tool, in
// which folder, and how to get the Apple Silicon one. Once a day per tool, never for the same one twice in a row.

enum IntelWatch {
    struct Hit: Equatable {
        let pid: pid_t
        var parent: pid_t = 0
        let path: String      // the program on disk
        let cwd: String       // where it runs
        /// "Node 20.12.2 (nvm)", "python3.11 (uv)", "redis-server (Intel Homebrew)", else the program's name.
        /// A program inside an app bundle is that app (Chrome's helpers are "Google Chrome").
        var app: String? {
            guard let r = path.range(of: ".app/") else { return nil }
            return ((String(path[..<r.lowerBound]) as NSString).lastPathComponent)
        }
        /// One tool = one program, or one app with all its helpers.
        var key: String { path.range(of: ".app/").map { String(path[..<$0.upperBound]) } ?? path }
        var name: String {
            if let app { return app }
            let file = (path as NSString).lastPathComponent
            if let r = path.range(of: #"/\.nvm/versions/node/v([0-9.]+)/"#, options: .regularExpression) {
                let v = path[r].split(separator: "/").last.map { String($0.dropFirst()) } ?? ""
                return "Node \(v) (nvm)"
            }
            if path.contains("/.local/share/uv/") || path.contains("/uv/python/") { return "\(file) (uv)" }
            if path.hasPrefix("/usr/local/Cellar/") || path.hasPrefix("/usr/local/opt/") || path.hasPrefix("/usr/local/bin/") { return "\(file) (Intel Homebrew)" }
            return file
        }
        var folder: String { (cwd as NSString).lastPathComponent }
        /// The command that replaces it with the Apple Silicon build, when we know one.
        var fix: String? {
            if let r = path.range(of: #"/\.nvm/versions/node/v([0-9.]+)/"#, options: .regularExpression) {
                let v = path[r].split(separator: "/").last.map { String($0.dropFirst()) } ?? ""
                return "arch -arm64 zsh -lc 'nvm uninstall \(v) && nvm install \(v)'"
            }
            if path.hasPrefix("/usr/local/") {
                let file = (path as NSString).lastPathComponent
                return "/opt/homebrew/bin/brew install \(file)"
            }
            return nil
        }
    }

    private static let P_TRANSLATED: Int32 = 0x0002_0000
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    /// Who macOS holds responsible for a process (the app whose name is on the warning). Not in the SDK headers.
    private static let responsible: Responsible? = {
        guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(s, to: Responsible.self)
    }()

    private static func info(_ pid: pid_t) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc(); var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        return kp
    }
    private static func path(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }
    private static func cwd(_ pid: pid_t) -> String {
        var v = proc_vnodepathinfo()
        let n = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, Int32(MemoryLayout<proc_vnodepathinfo>.size))
        guard n > 0 else { return "" }
        return withUnsafePointer(to: &v.pvi_cdir.vip_path) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
    }

    /// Rosetta processes this app (`owner`) answers for: its terminals' children, however deep, orphans too.
    /// `owner == nil`: every Rosetta process on the Mac (the `--intel-scan` check). ~1 ms for 800 processes.
    static func scan(owner: pid_t? = getpid()) -> [Hit] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard n > 0 else { return [] }
        var hits: [Hit] = []
        for pid in pids.prefix(n) where pid > 1 {
            guard let kp = info(pid), kp.kp_proc.p_flag & P_TRANSLATED != 0 else { continue }
            if let owner {
                if let responsible { guard responsible(pid) == owner else { continue } }
                else {   // no private call: walk up the parents
                    var p = pid, mine = false
                    for _ in 0..<32 { guard let k = info(p) else { break }; p = k.kp_eproc.e_ppid; if p == owner { mine = true; break }; if p <= 1 { break } }
                    guard mine else { continue }
                }
            }
            let p = path(pid)
            guard !p.isEmpty else { continue }
            hits.append(Hit(pid: pid, parent: kp.kp_eproc.e_ppid, path: p, cwd: cwd(pid)))
        }
        return hits
    }

    /// One line per tool: many processes of one program are one tool, and what an Intel tool starts runs as Intel
    /// too (an Intel Node opens Chrome under Rosetta), so only the tool at the top of each family is the cause.
    static func tools(_ hits: [Hit]) -> [Hit] {
        let all = Set(hits.map(\.pid))
        var seen = Set<String>()
        return hits.sorted { $0.pid < $1.pid }.filter { !all.contains($0.parent) && seen.insert($0.key).inserted }
    }

    static func message(_ h: Hit) -> String {
        let place = h.folder.isEmpty ? "" : " in \(h.folder)"
        return "Intel tool: “\(h.name)\(place): the cause of macOS's Intel warning”"
    }

    // MARK: the watch

    private static let toldKey = "intelToolsTold"   // [path: last day told]
    private static var timer: DispatchSourceTimer?
    private static let queue = DispatchQueue(label: "steerify.intel-watch", qos: .utility)

    /// Tools not mentioned today.
    static func fresh(_ tools: [Hit], today: String, told: [String: String]) -> [Hit] { tools.filter { told[$0.key] != today } }

    static func start(_ model: AppModel) {
        guard timer == nil, !CommandLine.arguments.contains("--background") else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 20, repeating: 60, leeway: .seconds(10))
        t.setEventHandler { [weak model] in
            let found = tools(scan())
            guard !found.isEmpty else { return }
            let today = ISO8601DateFormatter().string(from: Date()).prefix(10).description
            var told = Prefs.store.dictionary(forKey: toldKey) as? [String: String] ?? [:]
            guard let h = fresh(found, today: today, told: told).first else { return }
            told[h.key] = today
            Prefs.store.set(told, forKey: toldKey)
            DispatchQueue.main.async { model?.tellIntelTool(h) }
        }
        t.resume()
        timer = t
    }

    /// Test hook `--intel-demo <pid>`: the toast for what app `pid` runs as Intel right now, 2 s in.
    static func demo(_ model: AppModel, owner: pid_t) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if let h = tools(scan(owner: owner)).first { model.tellIntelTool(h) } else { NSLog("intel-demo: nothing Intel under \(owner)") }
        }
    }

    /// `Steerify --intel-scan [pid]`: the Rosetta processes app `pid` answers for (no pid: all on this Mac), as JSON.
    static func runCheck(_ args: [String]) -> Never {
        let owner = args.first.flatMap { Int32($0) }
        let hits = scan(owner: owner)
        let out: [[String: Any]] = tools(hits).map { h in
            ["pid": Int(h.pid), "path": h.path, "cwd": h.cwd, "name": h.name, "fix": h.fix ?? "", "message": message(h)]
        }
        let d = (try? JSONSerialization.data(withJSONObject: ["processes": hits.count, "tools": out], options: [.prettyPrinted, .sortedKeys])) ?? Data()
        FileHandle.standardOutput.write(d + Data("\n".utf8))
        exit(0)
    }
}

extension AppModel {
    /// The toast that names the tool; "Copy fix" puts the reinstall command on the clipboard when we know it.
    func tellIntelTool(_ h: IntelWatch.Hit) {
        let fix = h.fix
        showToast(IntelWatch.message(h), undo: fix.map { f in { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(f, forType: .string) } },
                  undoLabel: "Copy fix", seconds: 20)
    }
}
