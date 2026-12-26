import SwiftUI
import AppKit
import Network
import CryptoKit

// MARK: - Test Mac (chapter Mac app, deck second-mac, request r261222-190336)
//
// A second Mac running Steerify takes the tests that would open windows over your work. On your Mac ("desk") this keeps
// the jobs, the connection and what comes back; on the Test Mac ("station") it shows the pairing code, runs one job at a
// time and keeps the Mac awake. Files: TestMacPairing (code → key), TestMacLink (the wire), TestingBranch (what is
// tested), TestMacRunner (Claude there), TestMacViews / TestMacStation (the screens).

@MainActor
final class TestMac: ObservableObject {
    static let shared = TestMac()
    /// Test copies (`--background`) take part only with a folder of their own (STEERIFY_TESTMAC_DIR).
    static let enabled = !CommandLine.arguments.contains("--background") || TestMacStore.testDir != nil
    /// New jobs from `Steerify --mcp`. A test run has its own channel: its jobs never reach the app you use.
    nonisolated static let channel = Notification.Name("com.frenkfiore.steerify.testmac" + (TestMacStore.testDir.map { "." + String($0.hash) } ?? ""))

    enum Role: String { case desk, station }
    static let roleKey = "macRole"
    static var roleChosen: Bool { Prefs.store.string(forKey: roleKey) != nil }
    @Published private(set) var role = Role(rawValue: Prefs.store.string(forKey: roleKey) ?? "") ?? .desk

    weak var model: AppModel?
    private var observers: [NSObjectProtocol] = [], wakeObserver: NSObjectProtocol?
    private var wire: TestMacWire?
    @Published private(set) var connected = false

    // Your Mac
    @Published private(set) var peer: TestMacPeer?                 // the paired Mac, on either side
    enum StationState: String { case idle, busy, paused, locked }
    @Published private(set) var station: StationState = .idle
    @Published private(set) var lacks: [String] = []               // what the Test Mac still needs, in words
    @Published private(set) var jobs: [TestJob] = []
    @Published private(set) var line: String?                      // what Claude does there now
    @Published private(set) var frame: NSImage?                    // the live picture
    @Published private(set) var thumbs: [String: NSImage] = [:]    // by job id
    struct Countdown: Equatable { let job: String; var left: Int; static let total = 10 }
    @Published private(set) var countdown: Countdown?
    @Published var panelOpen = false { didSet { if panelOpen != oldValue { watch(panelOpen || bigOpen) } } }
    @Published var bigOpen = false { didSet { if bigOpen != oldValue { watch(panelOpen || bigOpen) } } }
    @Published private(set) var nearby: [TestMacNet.Found] = []
    @Published private(set) var pairingWith: String?
    @Published var pairError: String?
    @Published private(set) var unpaired = false                    // it shows a code: it no longer knows this Mac
    private var finder: NWBrowser?, browser: NWBrowser?, asker: NWBrowser?
    private var place: NWEndpoint?
    private var tries = 0
    private var handles: [String: FileHandle] = [:]
    private var received = 0

    // The Test Mac
    @Published private(set) var code: String?
    @Published private(set) var running: TestJob?
    @Published private(set) var runLine: String?
    @Published private(set) var next: [String] = []
    @Published private(set) var paused = false
    @Published private(set) var locked = false
    private var runner: TestMacRunner?
    private var pairListener: NWListener?, listener: NWListener?
    private var pairing: TestMacPairing?, pairWire: TestMacWire?
    private var wrongCodes = 0
    private var awake: NSObjectProtocol?
    private var watching = false, filming = false
    private var toSend: (id: String, state: TestJob.State, note: String?)?

    // MARK: Start

    private var started = false
    func start(_ m: AppModel?) {
        guard Self.enabled, !started else { return }
        started = true; model = m
        if role == .station { return startStation() }
        startDesk()
    }
    private func startDesk() {
        peer = TestMacStore.peer(.desk)
        jobs = TestJob.loadAll()
        // Left over from the last run of the app: they wait for the Test Mac, no countdown out of nowhere.
        for j in jobs where j.state == .waiting { change(j.id) { $0.hold = true } }
        observers.append(DistributedNotificationCenter.default().addObserver(forName: Self.channel, object: nil, queue: .main) { [weak self] n in
            let id = n.userInfo?["job"] as? String
            MainActor.assumeIsolated { if let id { self?.added(id) } }
        })
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tries = 0; self?.connect() }
        }
        look()
        pump()
    }

    func setRole(_ r: Role) {
        Prefs.store.set(r.rawValue, forKey: Self.roleKey)
        guard r != role else { return }
        stopAll()
        role = r
        if r == .station { startStation() } else { startDesk() }
    }
    private func stopAll() {
        runner?.stop()
        for l in [pairListener, listener] { l?.cancel() }
        for b in [finder, browser] { b?.cancel() }
        pairListener = nil; listener = nil; finder = nil; browser = nil; code = nil; pairing = nil; nearby = []; place = nil
        pairWire?.close(); wire?.close(); wire = nil; connected = false; countdown = nil; peer = nil
        listenForCode(false)
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }; observers = []
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); wakeObserver = nil }
        keepAwake(); TestMacReady.shared.stop(); lacks = []
        TestMacStation.shared.update()
    }

    // MARK: Your Mac: the connection

    /// Watch for the paired Mac. Bonjour tells when it comes and goes; nothing asks again and again.
    private func look() {
        browser?.cancel(); browser = nil
        guard role == .desk, let p = peer else { return }
        listenForCode(!connected)
        browser = TestMacNet.browse(TestMacNet.testService) { [weak self] found in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.place = found.first { $0.id == p.id || $0.id == "loopback" }?.endpoint
                self.tries = 0
                self.connect()
            }
        }
        connect()
    }

    /// While it is away: does it show a code? Then no connection can work until it is typed here.
    private func listenForCode(_ on: Bool) {
        guard on, let p = peer else { asker?.cancel(); asker = nil; unpaired = false; return }
        guard asker == nil else { return }
        asker = TestMacNet.browse(TestMacNet.pairService) { [weak self] f in
            MainActor.assumeIsolated { if let self, !self.connected { self.unpaired = f.contains { $0.id == p.id } } }
        }
    }

    /// Why the Test Mac can't take a test now, for the session that asked.
    var away: String {
        if connected { return station == .locked ? "it is locked: on it, set Require password to Never in Lock Screen settings" : "it is paused" }
        if unpaired { return "it no longer knows this Mac and shows a code: Settings › Test Mac, Disconnect, then type that code" }
        if place != nil { return "it is on the network but does not answer: is Steerify allowed under System Settings › Privacy & Security › Local Network, on both Macs?" }
        return "Steerify is not open on it, or it is not on this network"
    }

    static let patience = TestMacNet.loopback == nil ? 10.0 : 3.0       // seconds for a connection to be made

    private func connect() {
        guard role == .desk, wire == nil, let p = peer, let to = place ?? p.address.flatMap(TestMacNet.endpoint), let key = TestMacStore.key(.desk) else { return }
        let w = TestMacWire(NWConnection(to: to, using: TestMacNet.parameters(key)))
        wire = w
        w.onReady = { [weak self] in MainActor.assumeIsolated { self?.tries = 0; w.send(TestMacMessage("hello", ["name": TestMacStore.myName])); self?.sendNeeds(w) } }
        w.onMessage = { [weak self] m in MainActor.assumeIsolated { self?.fromStation(m) } }
        w.onEnd = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.wire === w else { return }
                self.wire = nil; self.connected = false; self.frame = nil
                self.listenForCode(true)
                self.closeFiles()
                self.pump()
                // Three tries, then only a sign of life (Bonjour, waking up, a new job) starts again.
                self.tries += 1
                if self.tries <= 3 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(self.tries * self.tries) * 2) { [weak self] in self?.connect() } }
            }
        }
        w.start()
        // One that never gets anywhere (macOS blocks the local network, a Mac that stopped answering) reports no error at
        // all, and while it hangs nothing else can connect: give it up, so the next try can.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self, weak w] in
            MainActor.assumeIsolated { if let w, let self, self.wire === w, !w.ready { w.close() } }
        }
    }

    /// The repos a test may come from and the tools they ask for: the Test Mac checks it has them (TestMacReady).
    private func sendNeeds(_ w: TestMacWire) {
        let projects = model?.projects ?? (ProcessInfo.processInfo.environment["STEERIFY_WORKSPACES"] == nil ? [] : ProjectStore.load())
        Task {
            let n = await Task.detached(priority: .utility) { TestMacNeed.all(projects) }.value
            if self.wire === w { w.send(TestMacMessage("needs", ["repos": n.map(\.wire)])) }
        }
    }

    private func fromStation(_ m: TestMacMessage) {
        let id = m.head["id"] as? String ?? ""
        switch m.type {
        case "status":
            station = StationState(rawValue: m.head["state"] as? String ?? "") ?? .idle
            lacks = (m.head["missing"] as? [String] ?? []).prefix(20).map { String($0.prefix(160)) }
            let has = m.head["job"] as? String
            if !connected {
                connected = true; listenForCode(false)
                // It restarted, or gave the job back: what it no longer has goes first in line again.
                for j in jobs where j.state == .running && j.id != has { change(j.id) { $0.state = .waiting; $0.step = 0; $0.started = nil } }
                if panelOpen || bigOpen { wire?.send(TestMacMessage("watch", ["on": true])) }
            } else if station == .paused || station == .locked {
                for j in jobs where j.state == .running && j.id != has { change(j.id) { $0.state = .waiting; $0.step = 0; $0.started = nil } }
            }
            pump()
        case "step": change(id) { if $0.state == .running { $0.step = min(m.head["n"] as? Int ?? 0, $0.steps.count) } }
        case "line": line = (m.head["text"] as? String).map { String($0.prefix(160)) }
        case "frame": frame = NSImage(data: m.bytes)
        case "thumb": if jobs.contains(where: { $0.id == id }), let i = NSImage(data: m.bytes) { thumbs[id] = i }
        case "file": receive(m, id)
        case "result":
            closeFiles()
            wire?.send(TestMacMessage("got", ["id": id]))
            guard let j = jobs.first(where: { $0.id == id }), j.state == .running || j.state == .waiting else { return }
            let r = TestJob.result(in: j.out)
            let s = TestJob.State(rawValue: m.head["state"] as? String ?? "") ?? .failed
            change(id) {
                $0.state = s == .done && r == nil ? .failed : [.done, .failed, .stopped].contains(s) ? s : .failed
                $0.ended = Date().timeIntervalSince1970
                $0.note = (m.head["note"] as? String).map { String($0.prefix(600)) } ?? r?.summary
                $0.passed = r?.steps.filter(\.ok).count
            }
            line = nil; frame = nil
            tellSessions()
            pump()
        default: break
        }
    }

    /// Pictures and the film, in pieces. The name is only a name: never a path, never hidden.
    private func receive(_ m: TestMacMessage, _ id: String) {
        guard let j = jobs.first(where: { $0.id == id && $0.open }), let raw = m.head["name"] as? String else { return }
        let name = (raw as NSString).lastPathComponent
        guard name == raw, !name.hasPrefix("."), name.count <= 80, ["png", "jpg", "jpeg", "json", "mov", "txt"].contains((name as NSString).pathExtension.lowercased()) else { return }
        let url = j.out.appendingPathComponent(name)
        if m.head["first"] as? Bool == true {
            if handles.isEmpty { received = 0 }
            try? handles[name]?.close()
            try? FileManager.default.createDirectory(at: j.out, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handles[name] = try? FileHandle(forWritingTo: url)
        }
        received += m.bytes.count
        guard received <= 2 << 30 else { return }
        try? handles[name]?.write(contentsOf: m.bytes)
    }
    private func closeFiles() { for h in handles.values { try? h.close() }; handles = [:] }

    // MARK: Your Mac: the jobs

    var current: TestJob? { jobs.first { $0.state == .running } }
    var waiting: [TestJob] { jobs.filter { $0.state == .waiting } }
    /// The Test Mac can take a job now, or will when the one it has is done.
    var available: Bool { connected && (station == .idle || station == .busy) }

    func jobs(of s: TerminalSession) -> [TestJob] { jobs.filter { j in j.session == s.id.uuidString || (j.item != nil && s.item?.ref == j.item) } }
    /// The one shown on the session's card: open, or ended in the last 10 minutes.
    func shown(_ s: TerminalSession) -> TestJob? {
        let mine = jobs(of: s)
        return mine.first { $0.state == .running } ?? mine.first { $0.state == .waiting }
            ?? mine.last.flatMap { j in j.ended.map { Date().timeIntervalSince1970 - $0 < 600 } == true ? j : nil }
    }

    private func change(_ id: String, _ f: (inout TestJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        var j = jobs[i]; f(&j)
        if j != jobs[i] { jobs[i] = j; j.save() }
    }
    /// A test the app itself sends: a check before a release, or of the release (ShipChecks.swift).
    func add(_ j: TestJob) { j.save(); added(j.id) }
    private func added(_ id: String) {
        guard role == .desk, !jobs.contains(where: { $0.id == id }), let j = TestJob.load(id) else { return }
        jobs.append(j)
        tries = 0; connect()
        // A connection being made gets a moment before the countdown says the Test Mac is off.
        DispatchQueue.main.asyncAfter(deadline: .now() + (connected ? 0 : 3)) { [weak self] in self?.pump() }
    }

    /// The next job goes to the Test Mac when it is free; when it is off or paused, the countdown starts.
    private func pump() {
        guard role == .desk else { return }
        if available {
            countdown = nil
            if station == .idle, current == nil, let j = waiting.first {
                change(j.id) { $0.state = .running; $0.step = 0; $0.hold = false; $0.started = Date().timeIntervalSince1970 }
                station = .busy; line = nil; frame = nil
                wire?.send(TestMacMessage("job", ["job": j.wire, "next": waiting.map(\.title)]))
            } else { wire?.send(TestMacMessage("next", ["next": waiting.map(\.title)])) }
            return
        }
        guard countdown == nil, let j = waiting.first(where: { !$0.hold }) else { return }
        countdown = Countdown(job: j.id, left: Countdown.total)
        tick()
    }
    private func tick() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, var c = self.countdown else { return }
            c.left -= 1
            if c.left > 0 { self.countdown = c; self.tick() } else { self.runHere(c.job) }
        }
    }
    /// Cancel on the countdown: the job waits until the Test Mac is back.
    func keepWaiting() {
        guard let c = countdown else { return }
        countdown = nil
        change(c.job) { $0.hold = true }
        pump()
    }
    /// The session that asked runs the test itself on this Mac, in the background.
    func runHere(_ id: String) {
        if countdown?.job == id { countdown = nil }
        guard let j = jobs.first(where: { $0.id == id }), j.open else { return }
        if j.state == .running { wire?.send(TestMacMessage("stop", ["id": id])) }
        let why = available ? nil : away
        change(id) { $0.state = .here; $0.ended = Date().timeIntervalSince1970; $0.note = why }
        tellSessions(); pump()
    }
    func stop(_ id: String) {
        guard let j = jobs.first(where: { $0.id == id }), j.open else { return }
        if j.state == .running { wire?.send(TestMacMessage("stop", ["id": id])) }
        if countdown?.job == id { countdown = nil }
        change(id) { $0.state = .stopped; $0.ended = Date().timeIntervalSince1970; $0.note = "You stopped it" }
        tellSessions(); pump()
    }

    static func message(_ j: TestJob, mac: String) -> String {
        let steps = j.steps.enumerated().map { "\($0.offset + 1)) \($0.element)" }.joined(separator: " ")
        switch j.state {
        case .here:
            return "Steerify: \(mac) can't take the test \"\(j.title)\"\(j.note.map { " (\($0))" } ?? ""), so run it yourself on this Mac, in the background: invisible or off screen first, "
                + "and a window that really must open stays behind the user's windows, never in front, never focused. "
                + "Leave out a step that can't be done that way and say so in the delivery. Steps: \(steps)"
        case .stopped: return "Steerify: the user stopped the test \"\(j.title)\" on \(mac). Don't send it again unless they ask."
        case .failed: return "Steerify: the test \"\(j.title)\" did not finish on \(mac): \((j.note ?? "no result").trimmingCharacters(in: CharacterSet(charactersIn: ". "))). What there is: \(j.out.path)"
        default:
            return "Steerify: \(mac) finished the test \"\(j.title)\": \(j.passed ?? 0) of \(j.steps.count) steps fine. Read \(j.out.path)/result.json and open the pictures in that folder"
                + (j.film ? " (film.mov is the recording)" : "") + ". Fix what failed and test again, or deliver with these pictures (copy them into the board's img folder)."
        }
    }

    /// Says how a job ended to the session that asked, when it can listen: a session that asks you for a permission would
    /// take the Enter as your yes, so it waits (called again on every state change, with the nudges).
    func tellSessions() {
        guard let model, role == .desk else { return }
        for j in jobs where !j.open && !j.told {
            let live = model.sessions.filter { $0.kind == .claude && $0.running && $0.projectId == j.projectId }
            guard let s = live.first(where: { $0.id.uuidString == j.session }) ?? live.first(where: { s in j.item.map(s.covers) ?? false }),
                  s.status == .idle || s.status == .working else { continue }
            change(j.id) { $0.told = true }
            s.submit(Self.message(j, mac: peer?.name ?? "the Test Mac"))
        }
    }

    private func watch(_ on: Bool) { if role == .desk { if !on { frame = nil }; wire?.send(TestMacMessage("watch", ["on": on])) } }

    // MARK: Your Mac: pairing

    func findNearby(_ on: Bool) {
        finder?.cancel(); finder = nil
        guard on, role == .desk else { nearby = []; return }
        finder = TestMacNet.browse(TestMacNet.pairService) { [weak self] f in MainActor.assumeIsolated { self?.nearby = f } }
    }
    func pair(_ to: NWEndpoint, name: String, address: String? = nil, code typed: String) {
        guard pairingWith == nil else { return }
        var talk = TestMacPairing(role: .desk, code: typed, id: TestMacStore.me, name: TestMacStore.myName)
        pairingWith = name; pairError = nil
        let w = TestMacWire(NWConnection(to: to, using: TestMacNet.parameters(nil)))
        pairWire = w
        var over = false
        func finish(_ error: String?) { over = true; pairingWith = nil; pairError = error; w.close(); pairWire = nil }
        w.onReady = { w.send(TestMacMessage(head: talk.hello())) }
        w.onEnd = { [weak self] why in
            MainActor.assumeIsolated { if !over, self != nil { finish("\(name) did not answer" + (why.map { " (\($0))" } ?? "")) } }
        }
        w.onMessage = { [weak self] m in
            MainActor.assumeIsolated {
                guard let self, !over else { return }
                switch talk.receive(m.head) {
                case .send(let x): w.send(TestMacMessage(head: x))
                case .failed(let why):
                    w.send(TestMacMessage("failed", ["why": why]))
                    finish(why == "wrong code" ? "That code is not right. \(name) shows a new one now." : why)
                case .done(var p, let key, _):
                    p.address = address
                    guard TestMacStore.set(.desk, p, key: key) else { return finish("The Keychain did not save the key") }
                    finish(nil)
                    self.peer = p; self.findNearby(false); self.tries = 0; self.look()
                }
            }
        }
        w.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { if !over { finish("\(name) did not answer") } }
    }
    func setAddress(_ a: String) {
        guard var p = peer else { return }
        let t = a.trimmingCharacters(in: .whitespaces)
        p.address = t.isEmpty ? nil : t
        _ = TestMacStore.set(role == .desk ? .desk : .station, p, key: nil)
        peer = p; tries = 0; connect()
    }
    func forget() {
        _ = TestMacStore.set(role == .desk ? .desk : .station, nil, key: nil)
        listenForCode(false)
        peer = nil; wire?.close(); wire = nil; connected = false; countdown = nil
        browser?.cancel(); browser = nil; listener?.cancel(); listener = nil
        if role == .station { runner?.stop(); showCode() }
        TestMacStation.shared.update()
    }

    // MARK: The Test Mac

    private func startStation() {
        peer = TestMacStore.peer(.station)
        let d = DistributedNotificationCenter.default()
        for (n, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            observers.append(d.addObserver(forName: Notification.Name(n), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if TestMacNet.loopback == nil { self?.screen(locked: on) } }
            })
        }
        // A test run (loopback) says itself when it is locked, whatever the screen it runs on does.
        locked = TestMacNet.loopback == nil && (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        TestMacReady.shared.changed = { [weak self] in self?.sendStatus() }
        TestMacReady.shared.start()
        if peer == nil { showCode() } else { listen() }
        keepAwake()
        TestMacStation.shared.update()
    }

    func screen(locked on: Bool) { locked = on; sendStatus() }

    /// Shows a code and answers whoever types it. One try per code: a wrong or broken-off attempt makes a new one.
    func showCode() {
        guard role == .station else { return }
        wrongCodes = 0; freshCode()
        guard pairListener == nil else { return }
        pairListener = TestMacNet.listen(TestMacNet.pairService, key: nil, failed: { [weak self] e in MainActor.assumeIsolated { self?.pairError = e; self?.hideCode() } }) { [weak self] w in
            MainActor.assumeIsolated { self?.answer(w) }
        }
    }
    func hideCode() { pairListener?.cancel(); pairListener = nil; code = nil; pairing = nil; pairWire?.close(); pairWire = nil }
    private func freshCode() { code = TestMacPairing.newCode(); pairing = nil }

    private func answer(_ w: TestMacWire) {
        guard pairWire == nil, let code else { w.c.cancel(); return }      // one at a time
        pairWire = w
        pairing = TestMacPairing(role: .station, code: code, id: TestMacStore.me, name: TestMacStore.myName)
        var talked = false, over = false
        func failed() {
            guard !over else { return }
            over = true; pairWire = nil
            guard talked else { return }
            wrongCodes += 1
            if wrongCodes >= 5 { hideCode(); pairError = "Five wrong codes. Press Show a code to try again." } else { freshCode() }
        }
        w.onEnd = { _ in MainActor.assumeIsolated { failed() } }
        w.onMessage = { [weak self] m in
            MainActor.assumeIsolated {
                guard let self, !over, self.pairing != nil else { return }
                talked = true
                switch self.pairing!.receive(m.head) {
                case .send(let x): w.send(TestMacMessage(head: x))
                case .failed(let why): w.send(TestMacMessage("failed", ["why": why])) { w.close() }
                case .done(let p, let key, let last):
                    guard TestMacStore.set(.station, p, key: key) else { return w.close() }
                    over = true
                    if let last { w.send(TestMacMessage(head: last)) { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { w.close() } } }
                    self.pairWire = nil; self.pairListener?.cancel(); self.pairListener = nil; self.code = nil; self.pairing = nil; self.pairError = nil
                    self.peer = p
                    self.wire?.close(); self.listen()
                    TestMacStation.shared.update()
                }
            }
        }
        w.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { if !over { w.close() } }
    }

    private func listen() {
        listener?.cancel(); listener = nil
        guard let key = TestMacStore.key(.station) else { pairError = "The key of this pairing is gone: connect again"; return showCode() }
        listener = TestMacNet.listen(TestMacNet.testService, key: key, failed: { [weak self] e in MainActor.assumeIsolated { self?.pairError = e } }) { [weak self] w in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Only a connection that knows the key gets here ready; the newest one is your Mac.
                w.onReady = { MainActor.assumeIsolated { self.wire?.close(); self.wire = w; self.connected = true; self.sendStatus(); self.sendResult() } }
                w.onMessage = { m in MainActor.assumeIsolated { if self.wire === w { self.fromDesk(m) } } }
                w.onEnd = { _ in MainActor.assumeIsolated { if self.wire === w { self.wire = nil; self.connected = false; self.watching = false } } }
                w.start()
            }
        }
    }
    private var state: StationState { paused ? .paused : locked ? .locked : running != nil || toSend != nil ? .busy : .idle }
    private func sendStatus() {
        guard role == .station else { return }
        wire?.send(TestMacMessage("status", ["state": state.rawValue, "job": running?.id ?? toSend?.id ?? "",
                                               "missing": TestMacReady.shared.missing.map { "\($0.title): \($0.sub)" }]))
    }

    private func fromDesk(_ m: TestMacMessage) {
        switch m.type {
        case "job":
            guard let w = m.head["job"] as? [String: Any], let j = TestJob(wire: w) else {
                let id = (m.head["job"] as? [String: Any])?["id"] as? String ?? ""
                wire?.send(TestMacMessage("result", ["id": id, "state": "failed", "note": "The Test Mac can't take this job: is Steerify the same version on both Macs?"]))
                return sendStatus()
            }
            guard state == .idle else { return sendStatus() }
            next = m.head["next"] as? [String] ?? []
            run(j)
        case "needs": TestMacReady.shared.told((m.head["repos"] as? [[String: Any]] ?? []).prefix(24).compactMap(TestMacNeed.init(wire:)))
        case "next": next = m.head["next"] as? [String] ?? []
        case "stop": if running?.id == m.head["id"] as? String { runner?.stop() }
        case "watch": watching = m.head["on"] as? Bool ?? false; film()
        case "got": if toSend?.id == m.head["id"] as? String { toSend = nil; sendStatus() }
        default: break
        }
    }

    private func run(_ job: TestJob) {
        var j = job; j.state = .running; j.started = Date().timeIntervalSince1970
        running = j; runLine = nil
        let r = TestMacRunner(j)
        runner = r
        r.onStep = { [weak self] n in
            guard let self, self.runner === r else { return }
            self.running?.step = n
            self.wire?.send(TestMacMessage("step", ["id": j.id, "n": n]))
            self.thumb(j.id)
        }
        r.onLine = { [weak self] s in
            guard let self, self.runner === r else { return }
            self.runLine = s; self.wire?.send(TestMacMessage("line", ["text": s]))
        }
        r.onEnd = { [weak self] s, note in
            guard let self, self.runner === r else { return }
            self.runner = nil; self.running = nil; self.runLine = nil
            if !(self.paused && s == .stopped) { self.toSend = (j.id, s, note) }      // paused: your Mac puts it back in line
            self.sendStatus(); self.sendResult()
            TestMacStation.shared.update()
            if s == .failed { TestMacReady.shared.check(fresh: true) }
        }
        sendStatus()
        TestMacStation.shared.update(); TestMacStation.shared.clear()
        r.start()
    }

    private func thumb(_ id: String) {
        Task { if let d = await TestMacScreen.jpeg(width: 320) { self.wire?.send(TestMacMessage("thumb", ["id": id], bytes: d)) } }
    }
    /// The live picture, about one a second, and only while your Mac shows it. The next one leaves when the last has gone.
    private func film() {
        guard watching, !filming, wire != nil else { return }
        filming = true
        Task {
            let d = watching && running != nil ? await TestMacScreen.jpeg(width: 1280) : nil
            let again = {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.filming = false; self.film() }
            }
            if let d, let w = wire { w.send(TestMacMessage("frame", bytes: d), then: again); if wire == nil { filming = false } } else { again() }
        }
    }

    /// The pictures, the film and the result, one after the other; again from the start if the connection was lost.
    private func sendResult() {
        guard let r = toSend, let w = wire else { return }
        let dir = TestJob.root.appendingPathComponent(r.id).appendingPathComponent("out")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") && $0 != "step" }.sorted().prefix(60)
        var queue = Array(names)
        func nextFile() {
            guard self.wire === w else { return }
            guard !queue.isEmpty else {
                w.send(TestMacMessage("result", ["id": r.id, "state": r.state.rawValue].merging(r.note.map { ["note": $0] } ?? [:]) { a, _ in a })); return
            }
            let name = queue.removeFirst()
            guard let h = try? FileHandle(forReadingFrom: dir.appendingPathComponent(name)) else { return nextFile() }
            func piece(_ first: Bool) {
                let d = (try? h.read(upToCount: 1 << 20)) ?? Data()
                if d.isEmpty && !first { try? h.close(); return nextFile() }
                w.send(TestMacMessage("file", ["id": r.id, "name": name, "first": first], bytes: d)) { MainActor.assumeIsolated { piece(false) } }
            }
            piece(true)
        }
        nextFile()
    }

    /// "Pause · I need this Mac": the job stops and goes back in line on your Mac.
    func setPaused(_ on: Bool) {
        paused = on
        if on { runner?.stop() }
        sendStatus(); keepAwake()
        TestMacStation.shared.update()
    }
    private func keepAwake() {
        let on = role == .station && peer != nil && !paused
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "This Mac runs Steerify's tests")
        } else if !on, let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
    }

    // MARK: Pictures for tests (`--testmac-demo`)

    func demo(_ what: String, model m: AppModel) {
        let p = TestMacPeer(id: "demo", name: role == .station ? "MacBook" : "Studio", address: nil, at: "")
        func job(_ title: String, _ state: TestJob.State, step: Int, _ s: TerminalSession?) -> TestJob {
            var j = TestJob(id: UUID().uuidString, projectId: m.project?.id ?? "", item: nil, session: s?.id.uuidString ?? "", title: title,
                            steps: ["Open a todo", "Press the date", "Pick Friday", "The label shows Fri", "Remove the date"], how: nil, film: false,
                            repo: "tiny-todo", origin: "", branch: "testing", commit: "", features: ["due-dates", "filter-active"])
            j.state = state; j.step = step; j.started = Date().timeIntervalSince1970 - 72; return j
        }
        let pic = ProcessInfo.processInfo.environment["STEERIFY_TESTMAC_DEMO_PIC"].flatMap { NSImage(contentsOfFile: $0) }
        switch what {
        case "code": role = .station; peer = nil; code = "482917"; TestMacReady.shared.demo(ok: true)
        case "ready", "missing": role = .station; peer = TestMacPeer(id: "demo", name: "MacBook", address: nil, at: ""); connected = true; TestMacReady.shared.demo(ok: what == "ready")
        case "lacks": peer = p; connected = true; lacks = ["GitHub: not signed in, can't open tiny-todo, tiny-site", "Node: tiny-site needs it"]
        case "nearby": role = .desk; peer = nil; nearby = [.init(id: "demo", name: "Studio", endpoint: .hostPort(host: "127.0.0.1", port: 9))]
        case "station": role = .station; peer = TestMacPeer(id: "demo", name: "MacBook", address: nil, at: ""); connected = true
            running = job("Add a due date", .running, step: 3, nil); next = ["Filter: Active", "Export"]; runLine = "Pick Friday in the calendar"
        case "idle", "locked", "off": role = .desk; peer = p; connected = what != "off"; station = what == "locked" ? .locked : .idle; lacks = []
        case "live", "away":
            let s = m.sessions.filter { $0.kind == .claude }
            peer = p
            var a = job("Add a due date", what == "live" ? .running : .waiting, step: what == "live" ? 3 : 0, s.first)
            if what == "away" { a.started = nil; countdown = Countdown(job: a.id, left: 7) } else {
                connected = true; station = .busy; frame = pic; line = "Pick Friday in the calendar"
                if let pic { thumbs[a.id] = pic }
                if CommandLine.arguments.contains("--testmac-panel") { panelOpen = true }
            }
            jobs = [a, job("Filter: Active", .waiting, step: 0, s.dropFirst().first)]
        default: break
        }
    }
}
