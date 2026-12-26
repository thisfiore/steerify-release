import Foundation
import Combine
import CryptoKit

/// Test hooks of the Test Mac, without any window (scripts/test-mac-test.sh).
enum TestMacCheck {
    /// Both sides of the pairing talk in memory, right and wrong codes, a third party in between; and the wire format.
    static func run() -> Never {
        var bad = 0
        func ok(_ what: String, _ v: Bool) { print((v ? "  ok    " : "  FAIL  ") + what); if !v { bad += 1 } }
        typealias Msg = [String: Any]
        enum End { case paired(SymmetricKey, SymmetricKey), failed(String, sent: Int) }
        /// Plays the talk; `tamper` may change what the desk's side sends (true) or the station's (false).
        func talk(_ a: String, _ b: String, tamper: ((Bool, Msg) -> Msg)? = nil) -> End {
            var d = TestMacPairing(role: .desk, code: a, id: "D", name: "MacBook"), s = TestMacPairing(role: .station, code: b, id: "S", name: "Studio")
            var m = d.hello(), toStation = true, sent = 0, stationKey: SymmetricKey?
            while sent < 60 {
                sent += 1
                // As on the wire: JSON there and back.
                let w = (try! JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: tamper?(toStation, m) ?? m))) as! Msg
                switch toStation ? s.receive(w) : d.receive(w) {
                case .send(let x): m = x
                case .failed(let why): return .failed(why, sent: sent)
                case .done(_, let k, let last): if let last { stationKey = k; m = last } else { return stationKey.map { .paired($0, k) } ?? .failed("one side only", sent: sent) }
                }
                toStation.toggle()
            }
            return .failed("endless", sent: sent)
        }
        func paired(_ e: End) -> Bool { if case .paired(let x, let y) = e { return x == y }; return false }
        ok("the right code pairs, both have the same key", paired(talk("482917", "482917")))
        if case .paired(let x, _) = talk("482917", "482917"), case .paired(let y, _) = talk("482917", "482917") { ok("a new key every time", x != y) } else { ok("a new key every time", false) }
        ok("a wrong last digit fails", !paired(talk("482918", "482917")))
        ok("a wrong first digit fails", !paired(talk("182917", "482917")))
        ok("five digits fail", !paired(talk("48291", "482917")))
        if case .failed(_, let n1) = talk("182917", "482917"), case .failed(_, let n6) = talk("482918", "482917") { ok("it stops at the first wrong digit", n1 < n6) } else { ok("it stops at the first wrong digit", false) }
        // Someone in between who swaps in their own keys: every proof is bound to the keys, so even the right code fails.
        let evil = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        ok("swapped keys fail with the right code", !paired(talk("482917", "482917") { _, m in var x = m; if x["pub"] != nil { x["pub"] = evil }; return x }))
        ok("a changed name fails", !paired(talk("482917", "482917") { d, m in var x = m; if d, x["name"] != nil { x["name"] = "Other" }; return x }))
        // A station sending the desk's own messages back to it (no code known) gets nowhere.
        var d = TestMacPairing(role: .desk, code: "482917", id: "D", name: "MacBook")
        if case .failed = d.receive(d.hello()) { ok("its own hello sent back is refused", true) } else { ok("its own hello sent back is refused", false) }
        let codes = (0..<2000).map { _ in TestMacPairing.newCode() }
        ok("codes have 6 digits and differ", codes.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isNumber) } && Set(codes).count > 1980)

        let msg = TestMacMessage("file", ["name": "1.png", "first": true], bytes: Data([0, 1, 2, 255]))
        let e = msg.encoded()!, r = TestMacMessage.decode(Data(e.dropFirst(4)))
        ok("a message survives the wire", r?.type == "file" && r?.bytes == msg.bytes && Int(TestMacMessage.uint32(e)) == e.count - 4)
        ok("a header longer than the message is refused", TestMacMessage.decode(Data([0, 0, 1, 0, 123, 125])) == nil)
        ok("too big is refused", TestMacMessage("file", bytes: Data(count: TestMacMessage.limit)).encoded() == nil)

        for (u, v) in [("git@github.com:me/app.git", true), ("https://github.com/me/app.git", true), ("ssh://git@host/x", true), ("ext::sh -c id", false),
                       ("--upload-pack=x", false), ("-x@h:y", false), ("ssh://-oProxyCommand=x/y", false), ("file:///etc", false)] {
            ok("clone \(u): \(v ? "yes" : "no")", TestingBranch.safe(u) == v)
        }
        ok("needs: only repos and tools it knows", TestMacNeed(wire: ["repo": "a", "origin": "git@github.com:me/a.git", "tools": ["node", "rm -rf ~"]])?.tools == ["node"]
            && TestMacNeed(wire: ["repo": "a", "origin": "ext::sh -c id"]) == nil && TestMacNeed(wire: ["repo": "a", "origin": "git@github.com:me/a.git"])?.host == "github.com")
        ok("git's no, in words", TestMacReady.why("fatal: could not read Username for 'https://github.com': terminal prompts disabled") == "not signed in"
            && TestMacReady.why("remote: Repository not found.") == "this account has no access" && TestMacReady.why("Could not resolve host: github.com") == "no connection")
        ok("Claude's no, in words", TestMacReady.claudeSays("Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login`") == "the sign-in has run out"
            && TestMacReady.claudeSays("Not logged in. Please run /login") == "not signed in")
        ok("a token in the address stays home", TestingBranch.clean("https://me:tok3n@github.com/me/app.git") == "https://github.com/me/app.git")
        let good: Msg = ["id": UUID().uuidString, "title": "T", "steps": ["a"], "origin": "https://h/x.git", "branch": "testing", "commit": String(repeating: "a", count: 40)]
        func job(_ k: String, _ v: Any) -> Bool { TestJob(wire: good.merging([k: v]) { _, n in n }) != nil }
        ok("a good job is taken", TestJob(wire: good) != nil)
        ok("bad ids, branches, commits are refused", !job("id", "../../x") && !job("branch", "--force") && !job("commit", "HEAD") && !job("steps", [String]()))
        print(bad == 0 ? "all fine" : "\(bad) failed"); exit(bad == 0 ? 0 : 1)
    }

    /// One Mac of the two, without windows: prints what changes, takes orders on stdin.
    @MainActor static func side(_ role: String) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let t = TestMac.shared
        Prefs.store.set(role, forKey: TestMac.roleKey)
        t.setRole(role == "station" ? .station : .desk)
        t.start(nil)
        var last = ""
        func show() {
                let s = role == "station"
                    ? "code=\(t.code ?? "-") peer=\(t.peer?.name ?? "-") link=\(t.connected) run=\(t.running.map { "\($0.title)#\($0.step)" } ?? "-") paused=\(t.paused) ready=\(TestMacReady.shared.found.map { "\($0.id):\($0.state == .ok ? "ok" : $0.sub)" }.joined(separator: "|"))"
                    : "peer=\(t.peer?.name ?? "-") link=\(t.connected) station=\(t.station.rawValue) count=\(t.countdown.map { String($0.left) } ?? "-") jobs=\(t.jobs.map { "\($0.title):\($0.state.rawValue)\($0.passed.map { "/\($0)" } ?? "")\($0.hold ? "!" : "")" }.joined(separator: ",")) error=\(t.pairError ?? "-") lacks=\(t.lacks.joined(separator: "|"))"
                if s != last { last = s; print(s) }
        }
        show()
        let look = t.objectWillChange.merge(with: TestMacReady.shared.objectWillChange).receive(on: DispatchQueue.main).sink { _ in MainActor.assumeIsolated { show() } }
        FileHandle.standardInput.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            for l in String(decoding: d, as: UTF8.self).split(separator: "\n") {
                let w = l.split(separator: " ").map(String.init)
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    switch w.first {
                    case "pair" where w.count > 1: t.findNearby(true); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if let f = t.nearby.first { t.pair(f.endpoint, name: f.name, code: w[1]) } }
                    case "stop": if let j = t.jobs.last(where: \.open) { t.stop(j.id) }
                    case "wait": t.keepWaiting()
                    case "pause": t.setPaused(true)
                    case "resume": t.setPaused(false)
                    case "lock": t.screen(locked: true)
                    case "unlock": t.screen(locked: false)
                    // The checks before a release of <product>, and of the release itself, with the plan of the board at <path>.
                    case "gate" where w.count > 2:
                        guard let p = ProjectStore.read(w[1]), let plan = TestPlan.load(w[1]) else { return print("GATE no plan") }
                        ShipChecks.shared.start(key: "k", project: p, product: w[2], parts: plan.parts(.beforeRelease, product: w[2], repo: nil), productRepo: nil) { end in
                            let g = ShipChecks.shared.gates["k"]
                            print("GATE \(end) " + (g?.checks.map { "\($0.part.id)=\($0.state)" + ($0.why.map { "(\($0))" } ?? "") }.joined(separator: " ") ?? ""))
                            ShipChecks.shared.drop("k")
                        }
                    case "move" where w.count > 3:
                        if let p = ProjectStore.read(w[1]), let to = TestPlanPart.Place(rawValue: w[3]) { TestPlan.move(w[2], to, in: p) }
                        print("MOVED")
                    case "drop": ShipChecks.shared.drop("k"); print("DROPPED \(ShipChecks.shared.gates.count)")
                    case "released" where w.count > 2:
                        guard let p = ProjectStore.read(w[1]), let plan = TestPlan.load(w[1]) else { return print("RELEASED no plan") }
                        ShipChecks.shared.released(plan.parts(.release, product: w[2], repo: nil), project: p, product: w[2], productRepo: nil, version: "v2", before: "v1") { print("RELEASED \(ShipChecks.read($0).0) \($0.title)") }
                    case "tell": print("TELL " + (t.jobs.last { $0.state != .waiting }.map { TestMac.message($0, mac: t.peer?.name ?? "") } ?? "-"))
                    default: break
                    }
                } }
            }
        }
        withExtendedLifetime(look) { RunLoop.main.run() }
        exit(0)
    }
}
