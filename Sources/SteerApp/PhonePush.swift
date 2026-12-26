import AppKit
import CryptoKit
import Foundation
import ImageIO

// MARK: - The iPhone rings when something waits and you are not at this Mac (request r261224-132838, deck ios-next)
//
// A new choice, test, deck or stuck session shows a toast here. When you are away (no keyboard or mouse for 3 minutes, or the
// screen is locked) it goes to the project's iPhones as a push: Mac → relay (relay/push.mjs) → Apple → iPhone. A toast you
// left unanswered becomes a push once you walk away. Answered on the Mac: its push leaves the iPhone by itself.
// What rings is what ⌘J walks (nextAcross), so the phone and the Mac never disagree on what waits.
// No polling: it looks when the board or a session changes, when the screen locks, and once more when the 3 minutes
// would be up, only while something is unanswered.
// The push carries the title and one line. Its picture goes the way of every phone picture: the repo's own side branch
// on GitHub (PicturesBranch), as a small copy.

struct PhoneCard {
    var key: String { projectId + "|" + ref }
    let projectId: String, projectName: String
    let ref: String            // test:<id> | choice:<id> | deck:<id> | session:<claude id>
    let kind: String           // test | choice | deck | session
    let title: String, line: String
    let sig: String            // changes when the same card is new again (a new version, a revised choice)
    var check = "", simple = false
    var pictures: [Picture] = []
    struct Picture { let id: String; let label: String; let rec: Bool; let file: String?; let crop: CGRect? }
}

@MainActor
final class PhonePushClock {
    static let shared = PhonePushClock()
    struct Seen: Codable { var sig: String; var state: String; var since: Date }     // state: old | waiting | pushed
    var seen: [String: Seen]? = (Prefs.store.data(forKey: "phonePush")).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) }
    var published: [String: Date] = [:]        // project id → its last trip to GitHub
    var doors: [String: (open: Bool, at: Date)] = [:]
    var repos: [String: String] = [:]
    var pending = false, observing = false, locked = false
    var again: DispatchWorkItem?
    /// When the change being looked at was noticed: a trip to GitHub that began after it carries the card.
    var noticed = Date()
    func save() { Prefs.store.set(try? JSONEncoder().encode(seen ?? [:]), forKey: "phonePush") }
}

enum PhonePush {
    static let awayAfter: Double = 180
    /// scripts/phone-push-test.sh: how long you have been away comes from a file, and the waits are short.
    nonisolated static let testing = ProcessInfo.processInfo.environment["STEERIFY_IDLE_FILE"] != nil
    /// Seconds since you last touched this Mac (keyboard, mouse, trackpad: any app).
    static func idle() -> Double {
        if let f = ProcessInfo.processInfo.environment["STEERIFY_IDLE_FILE"] {      // tests: scripts/phone-push-test.sh
            return (try? String(contentsOfFile: f, encoding: .utf8)).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Where the push's picture is in the repo: a small copy on the pictures branch, named after its source.
    static func path(_ file: String) -> String {
        let m = (try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "img/push/" + SHA256.hash(data: Data("\(file)-\(Int(m))".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }
    /// The small copy (at most 900 px, cut to the part the test is about), made once.
    static func small(_ file: String, crop: CGRect?) -> String? {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Steerify/push", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent((path(file) as NSString).lastPathComponent)
        if FileManager.default.fileExists(atPath: out.path) { return out.path }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil), var img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        if let c = crop, c.width > 0.05, c.height > 0.05 {
            let w = CGFloat(img.width), h = CGFloat(img.height)
            img = img.cropping(to: CGRect(x: c.minX * w, y: c.minY * h, width: c.width * w, height: c.height * h)) ?? img
        }
        let k = min(1, 900 / CGFloat(max(img.width, img.height)))
        let w = max(1, Int(CGFloat(img.width) * k)), h = max(1, Int(CGFloat(img.height) * k))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage(), let dst = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out.path : nil
    }
}

@MainActor
extension AppModel {
    func startPhonePush() {
        let c = PhonePushClock.shared
        guard TaskClock.enabled, !c.observing else { return }
        c.observing = true
        NotificationCenter.default.addObserver(forName: .steerifyBoardReloaded, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePhonePush() }
        }
        for (n, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { c.locked = on; if on { self?.schedulePhonePush() } }
            }
        }
        schedulePhonePush(after: PhonePush.testing ? 5 : 12)        // boards and sessions are in by then
    }

    /// Something may have changed: look once, a moment later (a burst of events is one look).
    func schedulePhonePush(after: Double = 2) {
        let c = PhonePushClock.shared
        guard c.observing, !c.pending else { return }
        c.pending = true; c.noticed = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in c.pending = false; self?.phonePushLook() }
    }

    /// What ⌘J walks, as cards for the phone, in its order. "Press Go on" needs the Mac: it is in the list, it never rings.
    func phoneCards() -> [PhoneCard] {
        nextAcross().compactMap { e in
            guard let p = projects.first(where: { $0.id == e.projectId }) else { return nil }
            let b = board(for: p), s = e.step
            func card(_ kind: String, _ ref: String, _ line: String, _ sig: String) -> PhoneCard {
                PhoneCard(projectId: p.id, projectName: p.name, ref: ref, kind: kind, title: s.title, line: p.name + " · " + line, sig: sig)
            }
            if s.reason.hasPrefix("session needs") {
                guard let t = sessions(of: p.id).first(where: { $0.running && $0.status == .waiting && ($0.item?.ref ?? "session:\($0.id)") == s.ref }), let id = t.claudeId else { return nil }
                return card("session", "session:" + id, "Claude needs your answer", id)
            }
            let id = s.ref.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            if s.ref.hasPrefix("test:"), let t = b.ships.first(where: { $0.id == id }) {
                var c = card("test", s.ref, t.version > 1 ? "new version to test" : "ready to test", "v\(t.version)-\(t.status)")
                let first = t.tests.first
                c.simple = t.tests.count == 1
                c.check = [first?.label, first?.check].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
                if let img = t.tests.lazy.compactMap(\.img).first ?? t.shots.first?.img { c.pictures = [.init(id: "", label: "", rec: false, file: b.phoneFile(img), crop: t.focus[img])] }
                return c
            }
            if s.ref.hasPrefix("choice:"), let d = b.decisions.first(where: { $0.id == id }) {
                var c = card("choice", s.ref, "choice, \(d.options.count) options", d.revisedAt ?? d.added ?? "")
                if !d.multi {
                    c.pictures = d.options.map { o in
                        let drawn = o.shot.flatMap(b.phoneFile) ?? (o.simple ? nil : MockSnapshots.shared.picture(for: o, boardDir: p.boardDir))
                        return .init(id: o.id, label: DecisionCard.name(o), rec: o.rec, file: drawn, crop: nil)
                    }
                }
                return c
            }
            if s.ref.hasPrefix("deck:"), let d = b.deck(id) {
                let left = b.pages(of: d).count - b.deckPicked(d)
                return card("deck", s.ref, left > 0 ? "deck, \(left) to pick" : "deck, ready to send", d.revisedAt ?? "")
            }
            return nil
        } + endedCards()
    }

    /// Sessions that finished their work ("A session ends" in the phone's Settings, off until you turn it on there:
    /// the relay rings only the phones that asked). Never counted in the badge: nothing waits on you.
    private func endedCards() -> [PhoneCard] {
        switcherProjects.flatMap { p in
            sessions(of: p.id).filter { $0.kind == .claude && $0.running && $0.status == .idle && isWrapped($0) }.compactMap { s in
                s.claudeId.map { PhoneCard(projectId: p.id, projectName: p.name, ref: "session:" + $0, kind: "ended", title: s.title, line: p.name + " · session finished", sig: "ended-" + $0) }
            }
        }
    }

    /// The pictures of the cards that ring or rang, for the pictures branch: (path in the board, small copy).
    func phonePushPictures(_ projectId: String) -> [PhoneCard.Picture] {
        let seen = PhonePushClock.shared.seen ?? [:]
        guard PhonePushClock.shared.doors[projectId]?.open == true else { return [] }
        return Array(phoneCards().filter { $0.projectId == projectId && seen[$0.key]?.state != "old" }.flatMap(\.pictures).filter { $0.file != nil }.prefix(24))
    }

    func phonePushLook() {
        let c = PhonePushClock.shared
        guard c.observing, TestMac.shared.role == .desk else { return }     // the Test Mac is always "away"
        c.again?.cancel(); c.again = nil
        let paired = switcherProjects.filter { RelayConfig.of($0) != nil }
        guard !paired.isEmpty else { return }
        let ids = Set(paired.map(\.id))
        let cards = phoneCards().filter { ids.contains($0.projectId) }
        let badge = cards.filter { $0.kind != "ended" }.count
        let now = Date()
        guard var seen = c.seen else {       // the first time: what waits already is not news
            c.seen = Dictionary(cards.map { ($0.key, .init(sig: $0.sig, state: "old", since: now)) }, uniquingKeysWith: { a, _ in a }); c.save(); return
        }
        let here = Set(cards.map(\.key))
        var gone: [String: [String]] = [:]
        for (k, v) in seen where !here.contains(k) {
            let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let p = paired.first(where: { $0.id == parts[0] }) else { continue }
            let b = board(for: p)
            if b.decisions.isEmpty && b.ships.isEmpty { continue }           // not read yet
            if v.state == "pushed" { gone[parts[0], default: []].append(parts[1]) }
            seen[k] = nil
        }
        for x in cards where seen[x.key]?.sig != x.sig { seen[x.key] = .init(sig: x.sig, state: "waiting", since: min(c.noticed, now)) }
        c.seen = seen; c.save()
        for (pid, refs) in gone { phonePushSend(pid, ["clear": refs, "badge": badge]) }

        for pid in Set(cards.filter { seen[$0.key]?.state == "waiting" }.map(\.projectId)) { checkPhoneDoor(pid) }
        // A project without a phone: nothing to ring, nothing to look at again.
        for x in cards where seen[x.key]?.state == "waiting" && c.doors[x.projectId]?.open == false { seen[x.key]?.state = "old" }
        c.seen = seen; c.save()
        let waiting = cards.filter { seen[$0.key]?.state == "waiting" }
        guard !waiting.isEmpty else { return }
        let idle = PhonePush.idle()
        guard c.locked || idle >= PhonePush.awayAfter else { return look(in: PhonePush.awayAfter - idle + 1) }
        // Away. Each card once its board is on GitHub, so the tap finds it (a board that can't get there: after 90 s anyway).
        let ready = waiting.filter { x in
            guard let s = seen[x.key]?.since else { return false }
            return c.doors[x.projectId] != nil && ((c.published[x.projectId] ?? .distantPast) >= s || x.kind == "session" || x.kind == "ended" || now.timeIntervalSince(s) > 90)
        }
        if ready.count < waiting.count { look(in: waiting.contains { c.doors[$0.projectId] == nil } ? 60 : 15) }
        // The first of the list goes last, so it is on top; one sound for all of them.
        for (i, x) in ready.reversed().enumerated() {
            c.seen?[x.key]?.state = "pushed"
            var o: [String: Any] = ["ref": x.ref, "kind": x.kind, "title": x.title, "line": x.line, "name": x.projectName, "badge": badge, "quiet": i < ready.count - 1]
            if !x.check.isEmpty { o["check"] = x.check }
            if x.simple { o["simple"] = true }
            if x.kind == "choice" {
                o["options"] = x.pictures.map { q -> [String: Any] in
                    var r: [String: Any] = ["id": q.id, "label": q.label, "rec": q.rec]
                    if let f = q.file { r["img"] = PhonePush.path(f) }
                    return r
                }
            }
            if let f = (x.pictures.first { $0.rec } ?? x.pictures.first)?.file ?? x.pictures.lazy.compactMap(\.file).first { o["img"] = PhonePush.path(f) }
            phonePushSend(x.projectId, o) { [weak self] sent in
                guard !sent else { return }                        // no network: it stays unanswered and goes later
                c.seen?[x.key]?.state = "waiting"; c.save(); self?.look(in: 60)
            }
        }
        c.save()
    }

    private func look(in s: Double) {
        let c = PhonePushClock.shared
        guard c.again == nil else { return }
        let w = DispatchWorkItem { [weak self] in c.again = nil; self?.phonePushLook() }
        c.again = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (PhonePush.testing ? 2 : max(1, s)), execute: w)
    }

    /// Is there an iPhone to ring on this project, and Apple's key on the relay? Asked at most every 10 minutes.
    private func checkPhoneDoor(_ pid: String) {
        let c = PhonePushClock.shared
        if let d = c.doors[pid], Date().timeIntervalSince(d.at) < 600 { return }
        guard let p = projects.first(where: { $0.id == pid }), let cfg = RelayConfig.of(p) else { return }
        let dir = p.boardDir
        Task.detached(priority: .utility) {
            var r = URLRequest(url: cfg.url.appendingPathComponent("v1/c/\(cfg.channel)/push")); r.timeoutInterval = 15
            guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
            let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
            let open = o["ready"] as? Bool == true && (o["phones"] as? Int ?? 0) > 0
            let repo = open ? Git.run(dir, ["remote", "get-url", "origin"]).flatMap(PhonePairing.githubRepo) : nil
            await MainActor.run {
                let first = c.doors[pid] == nil
                c.doors[pid] = (open && repo != nil, Date()); if let repo { c.repos[pid] = repo }
                if first { if open { self.scheduleBoardPublish(delay: 1) }; self.schedulePhonePush() }    // its pictures go up now
            }
        }
    }

    private func phonePushSend(_ pid: String, _ body: [String: Any], done: ((Bool) -> Void)? = nil) {
        guard let p = projects.first(where: { $0.id == pid }), let cfg = RelayConfig.of(p), let repo = PhonePushClock.shared.repos[pid] else { done?(true); return }
        var o = body; o["repo"] = repo
        var r = URLRequest(url: cfg.url.appendingPathComponent("v1/c/\(cfg.channel)/push"))
        r.httpMethod = "POST"; r.timeoutInterval = 20
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: o)
        URLSession.shared.dataTask(with: r) { _, resp, _ in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async { done?(code != 0 && code < 500) }
        }.resume()
    }
}

extension BoardStore {
    /// A board picture's file on this Mac, when it is there.
    func phoneFile(_ img: String) -> String? {
        guard !img.hasPrefix("http") else { return nil }
        let f = img.hasPrefix("/") ? img : (project.boardDir as NSString).appendingPathComponent(img)
        return FileManager.default.fileExists(atPath: f) ? f : nil
    }
}
