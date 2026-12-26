import Foundation

// MARK: - The testing branch (deck second-mac, page second-mac-code, note: "a git mode … a testing release where we got
// integration of multiple features")
//
// What the Test Mac builds. On top of any flow (main / worktree / pr): the release branch plus every feature being
// tested, merged in one branch, "testing". It is made with git's own plumbing (merge-tree, commit-tree), so no checkout
// moves, no file on disk changes and nothing is stashed: other sessions in the same folder notice nothing.
//   · A feature = a commit kept at refs/steerify/testing/<feature>. Once the release branch has it, it drops out.
//   · Two features that conflict: the one that asked for the test is in, the other is left out and named.
//   · Every new testing commit has the one before as a parent: it is pushed as a plain push, never forced, and a
//     "testing" branch Steerify did not make is left alone.
// Only commits travel, plus the uncommitted files the session names. Nothing untracked goes by accident.

struct TestingConfig: Codable, Hashable {
    var on: Bool?            // nil = on: features are tested together; false = each feature alone, on steer-test/<feature>
    var branch: String?      // nil = "testing"
}

struct TestingBranch {
    let repo: String             // the repo's main checkout
    let base: String             // its release branch
    var together = true
    var name = "testing"

    struct Built { var commit: String; var branch: String; var features: [String]; var leftOut: [String]; var notCommitted: [String] }
    struct Failure: Error { let why: String }

    static let trailer = "Steerify-Testing: 1"
    static let refs = "refs/steerify/testing/"

    init(repo: String, base: String, config: TestingConfig? = nil) {
        self.repo = repo; self.base = base
        together = config?.on ?? true
        if let b = config?.branch, !b.isEmpty { name = b }
    }

    // stdout and stderr apart: a warning must never end up inside a commit id.
    private func git(_ args: [String], in dir: String? = nil, env: [String: String] = [:]) -> (code: Int32, out: String, err: String) {
        let p = Process(), o = Pipe(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", dir ?? repo] + args
        p.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { _, n in n }.merging(env) { _, n in n }
        p.standardOutput = o; p.standardError = e; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "", "could not run git") }
        var err = Data()
        let g = DispatchGroup(); g.enter()
        DispatchQueue.global().async { err = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let out = o.fileHandleForReading.readDataToEndOfFile()
        g.wait(); p.waitUntilExit()
        func s(_ d: Data) -> String { String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        return (p.terminationStatus, s(out), s(err))
    }
    private func must(_ args: [String], in dir: String? = nil, env: [String: String] = [:], _ what: String) throws -> String {
        let r = git(args, in: dir, env: env)
        guard r.code == 0 else { throw Failure(why: "\(what): \(String((r.err.isEmpty ? r.out : r.err).suffix(400)))") }
        return r.out
    }
    private func commit(_ ref: String) -> String? {
        let r = git(["rev-parse", "--verify", "--quiet", ref + "^{commit}"]); return r.code == 0 && !r.out.isEmpty ? r.out : nil
    }

    /// The feature as it is in `workdir`: its last commit, plus `files` (uncommitted ones the session names) on top.
    private func snapshot(_ workdir: String, files: [String], feature: String) throws -> (commit: String, left: [String]) {
        let head = try must(["rev-parse", "HEAD"], in: workdir, "no commit to test")
        let top = try must(["rev-parse", "--show-toplevel"], in: workdir, "not a git folder")
        var named: [String] = []
        for f in files {
            let path = URL(fileURLWithPath: f, relativeTo: URL(fileURLWithPath: workdir, isDirectory: true)).standardizedFileURL.resolvingSymlinksInPath().path
            let root = URL(fileURLWithPath: top).resolvingSymlinksInPath().path + "/"
            guard path.hasPrefix(root) else { throw Failure(why: "\(f) is outside the repo") }
            named.append(String(path.dropFirst(root.count)))
        }
        // Changed but neither committed nor named: said back to the session, never sent (other sessions share this folder).
        let dirty = git(["diff", "--name-only", "HEAD"], in: top).out.split(separator: "\n").map(String.init)
        let left = dirty.filter { d in !d.hasPrefix(".steerify/") && !named.contains { d == $0 || d.hasPrefix($0 + "/") } }
        guard !named.isEmpty else { return (head, left) }
        let index = FileManager.default.temporaryDirectory.appendingPathComponent("steerify-index-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: index) }
        let env = ["GIT_INDEX_FILE": index]           // a private index: the folder's own stays as it is
        _ = try must(["read-tree", head], in: top, env: env, "reading the last commit")
        _ = try must(["add", "-A", "--"] + named.map { ":(literal)" + $0 }, in: top, env: env, "taking the files")   // an ignored file (.env) is refused here
        let tree = try must(["write-tree"], in: top, env: env, "writing the files")
        if tree == git(["rev-parse", head + "^{tree}"], in: top).out { return (head, left) }
        return (try must(["commit-tree", tree, "-p", head, "-m", "Test snapshot: \(feature)"], in: top, "snapshot"), left)
    }

    /// The features in testing now (their names), without those the release branch already has.
    func features() -> [String] {
        git(["for-each-ref", "--format=%(refname)", Self.refs]).out.split(separator: "\n").map { String($0.dropFirst(Self.refs.count)) }
    }
    func takeOut(_ feature: String) { _ = git(["update-ref", "-d", Self.refs + feature]) }

    /// Puts `feature` (as it is in `workdir`) on the testing branch and returns the commit to test. Nothing is pushed yet.
    func build(feature: String, workdir: String, files: [String]) throws -> Built {
        guard git(["check-ref-format", "refs/heads/" + name]).code == 0, name != base else { throw Failure(why: "\(name) can't be the testing branch") }
        let snap = try snapshot(workdir, files: files, feature: feature)
        let remote = git(["remote", "get-url", "origin"]).code == 0
        let target = together ? name : "steer-test/" + feature
        if remote {
            let f = git(["fetch", "--quiet", "--no-tags", "origin", "+refs/heads/\(base):refs/remotes/origin/\(base)"])
            guard f.code == 0 else { throw Failure(why: "could not reach origin: \(String(f.err.suffix(300)))") }
        }
        guard let start = commit("refs/remotes/origin/" + base) ?? commit("refs/heads/" + base) else { throw Failure(why: "no branch \(base)") }
        _ = try must(["update-ref", Self.refs + feature, snap.commit], "keeping the feature")

        var cur = start, inside: [String] = [], out: [String] = []
        for f in [feature] + (together ? features().filter { $0 != feature }.sorted() : []) {
            guard let c = commit(Self.refs + f) else { continue }
            if git(["merge-base", "--is-ancestor", c, start]).code == 0 {       // released: nothing left to test together
                if f != feature { takeOut(f) } else { inside.append(f) }
                continue
            }
            let m = git(["merge-tree", "--write-tree", "--name-only", cur, c])
            guard m.code == 0 else {
                if f == feature {
                    let where_ = m.out.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().prefix { !$0.isEmpty }.joined(separator: ", ")
                    throw Failure(why: m.code == 1 ? "it conflicts with \(base) in \(where_). Bring \(base) into your branch, then test again." : m.err)
                }
                out.append(f); continue
            }
            let tree = String(m.out.prefix { $0 != "\n" })
            if f != feature, tree == git(["rev-parse", cur + "^{tree}"]).out { takeOut(f); continue }   // squash-merged: adds nothing any more
            cur = try must(["commit-tree", tree, "-p", cur, "-p", c, "-m", "Testing: \(f)"], "merging \(f)")
            inside.append(f)
        }

        let done = try land(cur, on: target, remote: remote, message: "Testing: \(inside.joined(separator: " + "))")
        return Built(commit: done, branch: target, features: inside, leftOut: out, notCommitted: snap.left)
    }

    /// Exactly what a release of `product` would ship: the release branch as it is here (or on origin, when that is ahead),
    /// no other feature in it. On its own branch, steer-test/release-<product>. Nothing is pushed yet.
    func release(_ product: String) throws -> Built {
        let f = git(["fetch", "--quiet", "--no-tags", "origin", "+refs/heads/\(base):refs/remotes/origin/\(base)"])
        guard f.code == 0 else { throw Failure(why: "could not reach origin: \(String(f.err.suffix(300)))") }
        guard let there = commit("refs/remotes/origin/" + base) else { throw Failure(why: "no branch \(base) on origin") }
        let here = commit("refs/heads/" + base) ?? there
        func has(_ a: String, _ b: String) -> Bool { git(["merge-base", "--is-ancestor", b, a]).code == 0 }
        guard has(here, there) || has(there, here) else { throw Failure(why: "\(base) here and on origin went separate ways: bring them together first") }
        let cur = has(here, there) ? here : there, target = "steer-test/release-" + product
        let done = try land(cur, on: target, remote: true, message: "Testing before release: \(product)")
        return Built(commit: done, branch: target, features: [base], leftOut: [], notCommitted: [])
    }

    /// `cur`'s files as a new commit on top of the branch as it is now, so it only ever moves forward.
    private func land(_ cur: String, on target: String, remote: Bool, message: String) throws -> String {
        let old = try tip(of: target, remote: remote)
        let tree = try must(["rev-parse", cur + "^{tree}"], "reading the result")
        let done: String
        if let old, git(["rev-parse", old + "^{tree}"]).out == tree { done = old }
        else { done = try must(["commit-tree", tree] + (old.map { ["-p", $0] } ?? []) + ["-p", cur, "-m", message + "\n\n" + Self.trailer], "the testing commit") }
        _ = try must(["update-ref", "refs/steerify/built/" + target, done], "keeping the testing commit")
        return done
    }

    /// Where the testing branch stands; refuses one that somebody else made.
    private func tip(of target: String, remote: Bool) throws -> String? {
        guard remote else { return commit("refs/steerify/built/" + target) }
        let ls = try must(["ls-remote", "origin", "refs/heads/" + target], "could not reach origin")
        guard let sha = ls.split(whereSeparator: \.isWhitespace).first.map(String.init) else { return nil }
        if commit(sha) == nil { _ = try must(["fetch", "--quiet", "--no-tags", "origin", "refs/heads/" + target], "fetching \(target)") }
        guard git(["log", "-1", "--format=%B", sha]).out.contains(Self.trailer) else {
            throw Failure(why: "origin already has a branch \"\(target)\" that Steerify did not make. Pick another name in Release › Edit setup (release.testing.branch).")
        }
        return sha
    }

    func push(_ b: Built) throws {
        _ = try must(["push", "--quiet", "origin", "\(b.commit):refs/heads/\(b.branch)"], "could not push \(b.branch)")
    }

    /// The address the Test Mac clones from, without any password or token written in it.
    func origin() -> String? {
        let r = git(["remote", "get-url", "origin"])
        return r.code == 0 ? Self.clean(r.out) : nil
    }
    static func clean(_ url: String) -> String {
        guard url.lowercased().hasPrefix("http"), var c = URLComponents(string: url) else { return url }
        c.user = nil; c.password = nil
        return c.string ?? url
    }
    /// Only plain git addresses are cloned (no "ext::" helpers, no options); local folders in test runs alone.
    static func safe(_ url: String) -> Bool {
        if url.hasPrefix("https://") || url.hasPrefix("ssh://") { return !url.contains(where: \.isWhitespace) && !url.hasPrefix("ssh://-") }
        if url.range(of: #"^[A-Za-z0-9._]+@[A-Za-z0-9][A-Za-z0-9.-]*:[^\s:][^\s]*$"#, options: .regularExpression) != nil { return true }
        return TestMacStore.testDir != nil && url.hasPrefix("/")
    }
}
