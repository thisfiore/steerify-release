import SwiftUI

// The live board must never be left behind by git (request r261202-082918: "Live board can be left behind in a git
// autostash after a merge").
//
// What went wrong: `git pull --rebase --autostash` puts the uncommitted board files (sessions.json, board.json being
// edited…) in a stash, takes the remote commits, then re-applies the stash. When a remote commit changed the same
// file, the re-apply conflicts: git KEEPS the stash, leaves conflict markers (or the older committed file), and still
// exits 0. Nobody was told; the app then showed an older or empty board.
//
// Three guards:
// - SafePull: Steerify's own pulls. Never started when a local change and an incoming commit touch the same file;
//   if git still keeps an autostash, the pull is undone and the work tree is put back exactly as it was.
// - BoardGuard: an autostash made by anyone else (a session, you in a terminal) that holds board files shows a
//   warning on the board, with Restore (the files in use are saved first) or Dismiss.
// - BoardStore keeps the last good board on screen when a board file is unreadable (conflict markers).

enum SafePull {
    enum Outcome: Equatable {
        case pulled
        case blocked([String])     // these files changed here and on the remote: nothing was touched
        case rolledBack            // git kept an autostash: the pull was undone, everything is as before
        case failed                // any other failure (network, a rebase that does not apply): as before
    }

    static func lines(_ s: String?) -> [String] { (s ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty } }
    static func stashTop(_ root: String) -> String { Git.run(root, ["rev-parse", "-q", "--verify", "refs/stash"]) ?? "" }

    /// `git pull --rebase --autostash origin <branch>`, made safe. The caller has fetched already.
    static func run(_ root: String, _ branch: String) -> Outcome {
        let remote = "origin/" + branch
        guard let pre = Git.run(root, ["rev-parse", "HEAD"]), !pre.isEmpty else { return .failed }
        // A rebase or merge somebody else started: not ours to continue or abort.
        for mark in ["rebase-merge", "rebase-apply", "MERGE_HEAD"] {
            if let p = Git.run(root, ["rev-parse", "--git-path", mark]), !p.isEmpty {
                let full = p.hasPrefix("/") ? p : (root as NSString).appendingPathComponent(p)
                if FileManager.default.fileExists(atPath: full) { return .failed }
            }
        }
        let dirty = Set(lines(Git.run(root, ["-c", "core.quotepath=off", "diff", "--name-only", "HEAD"])))
        let incoming = Set(lines(Git.run(root, ["-c", "core.quotepath=off", "diff", "--name-only", "HEAD..." + remote])))
        let both = dirty.intersection(incoming).sorted()
        // STEERIFY_GUARD_NO_CHECK=1 (tests): skip this check, to exercise the undo below.
        if !both.isEmpty, ProcessInfo.processInfo.environment["STEERIFY_GUARD_NO_CHECK"] != "1" { report(root, .blocked(both), remote: remote); return .blocked(both) }

        let before = stashTop(root)
        let ok = Git.run(root, ["pull", "-q", "--rebase", "--autostash", "origin", branch]) != nil
        if !ok { _ = Git.run(root, ["rebase", "--abort"]) }      // not clean: as it was (git re-applies the autostash)
        // Did git keep an autostash? (a file changed between the check above and the pull)
        let after = stashTop(root)
        if !after.isEmpty, after != before, (Git.run(root, ["log", "-1", "--format=%s", after]) ?? "").hasSuffix("autostash") {
            // Undo the pull: back to the commit we were on, then the stash applies cleanly on its own base.
            if Git.run(root, ["rev-parse", after + "^1"]) == pre,
               Git.run(root, ["reset", "-q", "--hard", pre]) != nil,
               Git.run(root, ["stash", "pop", "-q", "--index"]) != nil || Git.run(root, ["stash", "pop", "-q"]) != nil {
                report(root, .rolledBack, remote: remote)
                return .rolledBack
            }
            return .failed       // the stash stays: BoardGuard shows it on the board
        }
        return ok ? .pulled : .failed
    }

    /// Tell the user once per remote state (publishes run every 30 s: never a toast each time).
    private static let lock = NSLock()
    nonisolated(unsafe) private static var told = Set<String>()
    private static func report(_ root: String, _ o: Outcome, remote: String) {
        let key = root + "@" + (Git.run(root, ["rev-parse", remote]) ?? "")
        lock.lock(); let first = told.insert(key).inserted; lock.unlock()
        guard first else { return }
        var files: [String] = []
        if case .blocked(let f) = o { files = f }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .steerifyPullHeld, object: nil, userInfo: ["root": root, "files": files]) }
    }
}

extension Notification.Name {
    /// A pull Steerify did not take, to keep the live board safe. userInfo: root, files.
    static let steerifyPullHeld = Notification.Name("SteerifyPullHeld")
}

/// Board files git set aside in an autostash.
struct BoardSetAside: Equatable {
    let root: String
    let sha: String
    let at: Date
    let files: [String]        // repo-relative, inside the board folder
}

@MainActor
final class BoardGuard: ObservableObject {
    static let shared = BoardGuard()
    @Published var setAside: [String: BoardSetAside] = [:]     // project id → what git set aside
    var running = false

    private nonisolated static func key(_ kind: String, _ root: String) -> String { "boardGuard.\(kind)." + root }

    /// Where the board lives in its repo. nil = not in git.
    nonisolated static func place(_ boardDir: String) -> (root: String, rel: String)? {
        guard let root = Git.run(boardDir, ["rev-parse", "--show-toplevel"]), !root.isEmpty else { return nil }
        let realRoot = (root as NSString).resolvingSymlinksInPath, realBoard = (boardDir as NSString).resolvingSymlinksInPath
        guard realBoard.hasPrefix(realRoot) else { return nil }
        return (root, String(realBoard.dropFirst(realRoot.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    /// Local git only (no network): is there a new autostash holding board files? Stashes that were already there the
    /// first time are never reported: only one that appears while Steerify knows the repo.
    nonisolated static func scan(boardDir: String) -> BoardSetAside? {
        guard let (root, rel) = place(boardDir) else { return nil }
        let d = Prefs.store
        let entries = SafePull.lines(Git.run(root, ["stash", "list", "--format=%H%x09%ct%x09%gs"])).map { $0.components(separatedBy: "\t") }.filter { $0.count >= 3 }
        let shas = entries.map { $0[0] }
        let seen = d.stringArray(forKey: key("seen", root))
        var pending = d.string(forKey: key("pending", root)) ?? ""
        if let seen {
            for e in entries where !seen.contains(e[0]) && e[2].hasSuffix("autostash") && pending.isEmpty {
                if !files(root, e[0], rel).isEmpty { pending = e[0] }
            }
        }
        if !pending.isEmpty, !shas.contains(pending) { pending = "" }        // popped or dropped since: nothing to say
        d.set(shas, forKey: key("seen", root))
        d.set(pending.isEmpty ? nil : pending, forKey: key("pending", root))
        guard !pending.isEmpty, let e = entries.first(where: { $0[0] == pending }) else { return nil }
        let fs = files(root, pending, rel)
        guard !fs.isEmpty else { return nil }
        return BoardSetAside(root: root, sha: pending, at: Date(timeIntervalSince1970: TimeInterval(e[1]) ?? 0), files: fs)
    }

    /// The board files a stash holds (changed or added; a deletion is nothing to bring back).
    nonisolated static func files(_ root: String, _ sha: String, _ rel: String) -> [String] {
        SafePull.lines(Git.run(root, ["-c", "core.quotepath=off", "diff", "--name-only", "--diff-filter=d", sha + "^1", sha, "--", rel.isEmpty ? "." : rel]))
    }

    /// Put the set-aside board files back. The files in use now are saved first; the stash itself is kept.
    /// Returns the folder with the saved files, nil when git refused.
    nonisolated static func restore(_ s: BoardSetAside) -> String? {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Steerify/board-backups/" + f.string(from: Date()))
        for rel in s.files {
            let src = URL(fileURLWithPath: s.root).appendingPathComponent(rel), dst = base.appendingPathComponent(rel)
            guard FileManager.default.fileExists(atPath: src.path) else { continue }
            try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? FileManager.default.copyItem(at: src, to: dst)) != nil else { return nil }   // no copy, no overwrite
        }
        guard Git.run(s.root, ["checkout", s.sha, "--"] + s.files) != nil else { return nil }
        _ = Git.run(s.root, ["reset", "-q", "--"] + s.files)          // back to "changed, not staged", as a live board is
        Prefs.store.set(nil, forKey: key("pending", s.root))
        return base.path
    }

    nonisolated static func dismiss(_ s: BoardSetAside) { Prefs.store.set(nil, forKey: key("pending", s.root)) }
}

@MainActor
extension AppModel {
    func startBoardGuard() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBoardGuard() }
        }
        NotificationCenter.default.addObserver(forName: .steerifyBoardReloaded, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBoardGuard() }
        }
        NotificationCenter.default.addObserver(forName: .steerifyPullHeld, object: nil, queue: .main) { [weak self] n in
            let root = n.userInfo?["root"] as? String ?? "", files = n.userInfo?["files"] as? [String] ?? []
            MainActor.assumeIsolated {
                guard let self, let p = self.projects.first(where: { BoardGuard.place($0.boardDir)?.root == root }) else { return }
                let what = files.isEmpty ? "" : ": " + files.prefix(2).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + " changed on both sides"
                self.showToast("Update from GitHub is waiting\(what). Your board is untouched.", projectId: p.id)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.checkBoardGuard() }
    }

    func checkBoardGuard() {
        let g = BoardGuard.shared
        guard !g.running else { return }
        g.running = true
        let list = projects.map { ($0.id, $0.boardDir) }
        DispatchQueue.global(qos: .utility).async {
            var found: [String: BoardSetAside] = [:]
            for (id, dir) in list { if let s = BoardGuard.scan(boardDir: dir) { found[id] = s } }
            DispatchQueue.main.async {
                g.running = false
                if g.setAside != found { g.setAside = found }
            }
        }
    }
}

/// The warning on the board (every tab): git set the live board aside.
struct BoardGuardBar: View {
    let board: BoardStore
    @EnvironmentObject var model: AppModel
    @ObservedObject private var guardian = BoardGuard.shared
    @State private var working = false

    static func when(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'today' HH:mm" : "d MMM HH:mm"
        return f.string(from: d)
    }

    var body: some View {
        if let s = guardian.setAside[board.project.id] {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Git set your live board aside (\(Self.when(s.at))). What you see may be older.")
                        .font(.system(size: S(12.5), weight: .semibold)).foregroundStyle(Brand.cream)
                    Text("\(s.files.count) board file\(s.files.count == 1 ? "" : "s") in a git autostash: "
                         + s.files.prefix(4).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                         + (s.files.count > 4 ? "…" : "") + ". Restore saves the files in use first.")
                        .font(.system(size: S(11))).foregroundStyle(Brand.mute).lineLimit(2)
                }
                Spacer()
                Button { BoardGuard.dismiss(s); model.checkBoardGuard() } label: { PixelGhost(title: "Dismiss") }
                    .buttonStyle(SteerButton())
                ActionButton(title: working ? "Restoring…" : "Restore board", icon: "test", primary: true) { restore(s) }
                    .disabled(working)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Brand.amberDim.opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Brand.amber.opacity(0.55)))
            .padding(.horizontal, 12).padding(.top, 6)
            // Test hook: `--press-restore-board` presses Restore as soon as the bar shows.
            .onAppear { if CommandLine.arguments.contains("--press-restore-board") { restore(s) } }
        }
    }

    private func restore(_ s: BoardSetAside) {
        working = true
        let pid = board.project.id
        DispatchQueue.global(qos: .userInitiated).async {
            let saved = BoardGuard.restore(s)
            DispatchQueue.main.async {
                working = false
                if saved != nil {
                    board.reread()
                    model.showToast("Board restored. The files it replaced are saved in Application Support/Steerify/board-backups.", projectId: pid)
                } else {
                    model.showToast("Could not restore the board: nothing was changed. The files are still in git stash.", projectId: pid)
                }
                model.checkBoardGuard()
            }
        }
    }
}

/// `Steerify --board-guard-check pull <repo> <branch>` | `scan <board>` | `restore <board>`: the guards from a terminal (tests).
enum BoardGuardCheck {
    static func run(_ a: [String]) -> Never {
        func out(_ s: String) -> Never { print(s); exit(0) }
        guard a.count >= 2 else { out("usage: pull <repo> <branch> | scan <board> | restore <board>") }
        switch a[0] {
        case "pull":
            _ = Git.run(a[1], ["fetch", "-q", "origin", a.count > 2 ? a[2] : "main"])
            switch SafePull.run(a[1], a.count > 2 ? a[2] : "main") {
            case .pulled: out("pulled")
            case .blocked(let f): out("blocked " + f.joined(separator: ","))
            case .rolledBack: out("rolledBack")
            case .failed: out("failed")
            }
        case "scan":
            if let s = BoardGuard.scan(boardDir: a[1]) { out("setAside " + s.sha.prefix(7) + " " + s.files.joined(separator: ",")) }
            out("none")
        case "restore":
            guard let s = BoardGuard.scan(boardDir: a[1]) else { out("none") }
            out(BoardGuard.restore(s).map { "restored, saved in " + $0 } ?? "refused")
        default: out("unknown")
        }
        exit(0)
    }
}
