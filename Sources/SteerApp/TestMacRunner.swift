import Foundation
import AppKit
import ScreenCaptureKit
import CryptoKit

// MARK: - Test Mac: the job, and Claude running it there (deck second-mac, page second-mac-moves: only the test jobs)

/// One test job. On your Mac it lives in testmac/jobs/<id>/job.json, with what came back in out/.
struct TestJob: Codable, Identifiable, Equatable {
    enum State: String, Codable { case waiting, running, done, failed, stopped, here }
    var id: String
    var projectId: String
    var item: String?            // the board item of the session that asked
    var session: String          // TerminalSession.id
    var title: String
    var steps: [String]
    var how: String?             // how to build / start what is tested
    var film = false
    var repo: String
    var origin: String
    var branch: String
    var commit: String
    var features: [String] = []
    var state: State = .waiting
    var hold = false             // the countdown was cancelled: it waits for the Test Mac
    var step = 0                 // the step being tested, from 1
    var note: String?            // why it failed / the summary
    var passed: Int?
    var created: Double = Date().timeIntervalSince1970
    var started: Double?
    var ended: Double?
    var told = false             // the session knows how it ended
    var part: String?            // the part of the project's test plan (TestPlan.swift)

    var open: Bool { state == .waiting || state == .running }
    /// What the Test Mac gets: the job without anything about this Mac's folders or sessions.
    var wire: [String: Any] {
        ["id": id, "title": title, "steps": steps, "how": how ?? "", "film": film, "repo": repo, "origin": origin,
         "branch": branch, "commit": commit, "features": features]
    }
    init(id: String, projectId: String, item: String?, session: String, title: String, steps: [String], how: String?, film: Bool,
         repo: String, origin: String, branch: String, commit: String, features: [String]) {
        self.id = id; self.projectId = projectId; self.item = item; self.session = session; self.title = title; self.steps = steps
        self.how = how; self.film = film; self.repo = repo; self.origin = origin; self.branch = branch; self.commit = commit; self.features = features
    }
    /// On the Test Mac: checked, it becomes folder names and git arguments.
    init?(wire w: [String: Any]) {
        func s(_ k: String) -> String { w[k] as? String ?? "" }
        guard UUID(uuidString: s("id")) != nil, !s("title").isEmpty, let steps = w["steps"] as? [String], !steps.isEmpty, steps.count <= 20,
              s("commit").range(of: "^[0-9a-f]{40,64}$", options: .regularExpression) != nil,
              s("branch").range(of: #"^[A-Za-z0-9][A-Za-z0-9._/-]*$"#, options: .regularExpression) != nil,
              TestingBranch.safe(s("origin")) else { return nil }
        self.init(id: s("id"), projectId: "", item: nil, session: "", title: s("title"), steps: steps, how: s("how").isEmpty ? nil : s("how"),
                  film: w["film"] as? Bool ?? false, repo: s("repo"), origin: s("origin"), branch: s("branch"), commit: s("commit"),
                  features: w["features"] as? [String] ?? [])
    }

    static var root: URL { TestMacStore.dir.appendingPathComponent("jobs", isDirectory: true) }
    var dir: URL { Self.root.appendingPathComponent(id, isDirectory: true) }
    var out: URL { dir.appendingPathComponent("out", isDirectory: true) }
    func save() {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: dir.appendingPathComponent("job.json"), options: .atomic) }
    }
    static func load(_ id: String) -> TestJob? {
        guard UUID(uuidString: id) != nil, let d = try? Data(contentsOf: root.appendingPathComponent(id).appendingPathComponent("job.json")) else { return nil }
        return try? JSONDecoder().decode(TestJob.self, from: d)
    }
    /// Newest last; only the last 40 are kept on disk.
    static func loadAll() -> [TestJob] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let all = names.compactMap(load).sorted { $0.created < $1.created }
        for old in all.dropLast(40) where !old.open { try? FileManager.default.removeItem(at: old.dir) }
        return Array(all.suffix(40))
    }

    /// result.json, as Claude writes it on the Test Mac.
    struct Result: Codable { struct Step: Codable { var text: String; var ok: Bool; var note: String?; var img: String? }; var summary: String?; var steps: [Step] }
    static func result(in out: URL) -> Result? {
        (try? Data(contentsOf: out.appendingPathComponent("result.json"))).flatMap { try? JSONDecoder().decode(Result.self, from: $0) }
    }
}

/// Runs one job on the Test Mac: the project's own folder there at the testing commit, then Claude with the steps.
final class TestMacRunner {
    let job: TestJob
    var onStep: ((Int) -> Void)?                 // main queue, as the two below
    var onLine: ((String) -> Void)?
    var onEnd: ((TestJob.State, String?) -> Void)?
    private var process: Process?
    private var stopped = false
    private var ended = false
    private let queue = DispatchQueue(label: "steerify.testmac.runner")
    private let film = TestMacFilm()
    static let limit: TimeInterval = 45 * 60

    init(_ job: TestJob) { self.job = job }

    /// One folder per project, kept between jobs: dependencies, build caches and the .env you put there stay.
    static func folder(for origin: String, repo: String) -> URL {
        let h = SHA256.hash(data: Data(origin.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let n = BoardFiles.slug(repo)
        return TestMacStore.dir.appendingPathComponent("projects", isDirectory: true).appendingPathComponent((n.isEmpty ? "project" : n) + "-" + h, isDirectory: true)
    }

    func start() {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: job.out)
            try? FileManager.default.createDirectory(at: job.out, withIntermediateDirectories: true)
            line("Getting the code")
            if let why = checkout() { return end(.failed, why) }
            DispatchQueue.main.async { self.launch() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.limit) { [weak self] in
            guard let self, !self.ended else { return }
            self.stop(); self.end(.failed, "It took longer than \(Int(Self.limit / 60)) minutes")
        }
    }

    func stop() {
        stopped = true
        guard let p = process, p.isRunning else { return }
        p.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if p.isRunning { p.terminate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }

    private func line(_ s: String) { DispatchQueue.main.async { self.onLine?(s) } }
    private func end(_ s: TestJob.State, _ note: String?) {
        DispatchQueue.main.async { [self] in
            guard !ended else { return }
            ended = true
            film.stop { self.onEnd?(self.stopped && s != .done ? .stopped : s, note) }
        }
    }

    private func checkout() -> String? {
        let dir = Self.folder(for: job.origin, repo: job.repo)
        func git(_ a: [String]) -> (ok: Bool, out: String) {
            guard !stopped else { return (false, "stopped") }
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = a
            // Nobody sits here: fail instead of asking for a password or a host key.
            p.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes"]) { _, n in n }
            p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return (false, "git is not installed: run xcode-select --install on the Test Mac") }
            let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return (p.terminationStatus == 0, String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) {
            try? FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
            let c = git(["clone", "--quiet", "--no-checkout", "--filter=blob:none", "--", job.origin, dir.path])
            if !c.ok { return "The Test Mac can't get \(job.repo): \(c.out.suffix(300)). Its waiting screen shows what is missing, with a button to fix it." }
        }
        let f = git(["-C", dir.path, "fetch", "--quiet", "--no-tags", "origin", "refs/heads/" + job.branch])
        if !f.ok { return "The Test Mac can't get the branch \(job.branch): \(f.out.suffix(300))" }
        // Tracked files as in the testing commit; what git ignores (node_modules, .env, caches) stays.
        for a in [["checkout", "--quiet", "--force", "--detach", job.commit], ["clean", "-fdq"]] {
            let r = git(["-C", dir.path] + a)
            if !r.ok { return "The Test Mac could not open the testing version: \(r.out.suffix(300))" }
        }
        return nil
    }

    var brief: String {
        let steps = job.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return """
        You are testing a build on a Test Mac: a spare Mac used only for this. Nobody works on it, so windows may open and take the focus.
        Test: \(job.title)
        This folder is the project at the testing version (branch \(job.branch), with: \(job.features.joined(separator: ", "))).
        \(job.how.map { "How to build and start it: " + $0 } ?? "Find in the README how to build and start it.")

        Steps:
        \(steps)

        For every step, in order:
        - first run: echo <number> > "$STEERIFY_TEST_OUT/step"
        - do it in the real app, as a user would, and look at the result yourself
        - take a picture of what the step is about, on the feature and not the whole screen, at least 1400 px wide: \
        "$STEERIFY_TEST_OUT/<number>.png" (screencapture -x, with -l <window id> or -R x,y,w,h). Open it to check it shows the right thing.
        \(job.film ? "The screen is being filmed for you: move calmly, one action at a time.\n" : "")
        Then write "$STEERIFY_TEST_OUT/result.json": {"summary": "<one line>", "steps": [{"text": "<the step>", "ok": true, "note": "<what you saw, short>", "img": "1.png"}]}
        ok is true only if you saw it work. A step you could not do is ok: false, with why in the note.

        Only test: change no code, commit nothing, push nothing, deploy nothing, send nothing to anyone. Quit what you started when you are done.
        """
    }

    @MainActor private static func claude() -> String? {
        if TestMacStore.testDir != nil, let c = ProcessInfo.processInfo.environment["STEERIFY_TESTMAC_CLAUDE"] { return c }
        return CloudRoutine.claudePath()
    }

    private func launch() {
        guard !stopped else { return end(.stopped, nil) }
        guard let claude = MainActor.assumeIsolated({ Self.claude() }) else { return end(.failed, "Claude Code is not installed on the Test Mac") }
        let p = Process(), out = Pipe(), inp = Pipe()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        // A login shell, so the project's tools (node, brew…) are on the PATH. "auto": Claude Code's own check approves or refuses.
        p.arguments = ["-l", "-c", "exec \"$0\" \"$@\"", claude, "-p", "--output-format", "stream-json", "--verbose",
                       "--permission-mode", "auto", "--add-dir", job.out.path]
        p.currentDirectoryURL = Self.folder(for: job.origin, repo: job.repo)
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("STEERIFY_") && !$0.key.hasPrefix("CLAUDE") }
        env["STEERIFY_TEST_OUT"] = job.out.path
        p.environment = env
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = inp
        var last = "", text: String?
        queue.async { [self] in
            guard (try? p.run()) != nil else { return end(.failed, "Claude Code did not start on the Test Mac") }
            DispatchQueue.main.async { self.process = p; if self.stopped { self.stop() }; if self.job.film { self.film.start(to: self.job.out.appendingPathComponent("film.mov")) } }
            try? inp.fileHandleForWriting.write(contentsOf: Data(brief.utf8)); try? inp.fileHandleForWriting.close()
            // One JSON event per line; every event is also the moment to look which step it is on (nothing polls).
            var buf = Data()
            while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                buf.append(d)
                while let nl = buf.firstIndex(of: 10) {
                    let ev = (try? JSONSerialization.jsonObject(with: buf[buf.startIndex..<nl])) as? [String: Any]
                    buf.removeSubrange(buf.startIndex...nl)
                    if ev?["type"] as? String == "result" { text = ev?["result"] as? String }
                    for c in ((ev?["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? [] where c["type"] as? String == "tool_use" {
                        let i = c["input"] as? [String: Any]
                        if let s = i?["description"] as? String ?? c["name"] as? String { line(String(s.prefix(120))) }
                    }
                    let st = (try? String(contentsOf: job.out.appendingPathComponent("step"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if st != last, let n = Int(st), (1...job.steps.count).contains(n) { last = st; DispatchQueue.main.async { self.onStep?(n) } }
                }
            }
            p.waitUntilExit()
            guard let r = TestJob.result(in: job.out) else {
                return end(.failed, "No result: " + String((text ?? "Claude Code stopped (exit \(p.terminationStatus)). Is it signed in on the Test Mac?").prefix(400)))
            }
            end(.done, r.summary)
        }
    }
}

/// The Test Mac's screen: the live picture (only while somebody looks) and the film of a job.
enum TestMacScreen {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    static func jpeg(width: Int) async -> Data? {
        guard allowed, let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let d = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? c.displays.first else { return nil }
        let cfg = SCStreamConfiguration()
        cfg.width = width; cfg.height = width * d.height / max(d.width, 1); cfg.showsCursor = true
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg) else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    }
}

final class TestMacFilm: NSObject, SCRecordingOutputDelegate {
    private var stream: SCStream?
    private var finished: (() -> Void)?
    private var wanted = false

    func start(to url: URL) {
        guard TestMacScreen.allowed else { return }
        wanted = true
        Task { @MainActor in
            guard let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let d = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? c.displays.first, wanted else { return }
            let f = SCContentFilter(display: d, excludingWindows: []), cfg = SCStreamConfiguration()
            cfg.width = min(Int(CGFloat(d.width) * CGFloat(f.pointPixelScale)), 3840)
            cfg.height = cfg.width * d.height / max(d.width, 1) / 2 * 2
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            let o = SCRecordingOutputConfiguration(); o.outputURL = url; o.outputFileType = .mov; o.videoCodecType = .hevc
            let s = SCStream(filter: f, configuration: cfg, delegate: nil)
            guard (try? s.addRecordingOutput(SCRecordingOutput(configuration: o, delegate: self))) != nil,
                  (try? await s.startCapture()) != nil else { return }
            if wanted { stream = s } else { try? await s.stopCapture() }
        }
    }
    /// Calls back once the file is closed (or after 6 s at most: a test never hangs on its film).
    func stop(_ then: @escaping () -> Void) {
        wanted = false
        guard let s = stream else { return then() }
        stream = nil
        finished = then
        Task { try? await s.stopCapture() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.close() }
    }
    private func close() { let f = finished; finished = nil; f?() }
    func recordingOutputDidFinishRecording(_ o: SCRecordingOutput) { DispatchQueue.main.async { self.close() } }
    func recordingOutput(_ o: SCRecordingOutput, didFailWithError e: Error) { DispatchQueue.main.async { self.close() } }
}
