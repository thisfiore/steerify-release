import Foundation
import CryptoKit

// MARK: - Test Mac: pairing (deck second-mac, page second-mac-connect: a code on the other Mac's screen)
//
// The Test Mac shows 6 digits; you type them on your Mac. Six digits are far too few to be an encryption key, so they
// never travel and are never used as one. Both Macs prove, one digit at a time, that they know the code (the passkey
// scheme of Bluetooth pairing): each side first commits to its guess for the digit, bound to both public keys, then
// opens the commitment. Someone in between learns a digit only after having had to guess it: one try in a million,
// and a wrong digit ends the attempt and changes the code. What is left is a random 256-bit key (X25519) that the
// link uses from then on (TestMacLink.swift); the code is worth nothing afterwards.

/// The other Mac, once paired. The key lives in the Keychain, the rest in testmac.json.
struct TestMacPeer: Codable, Equatable {
    var id: String
    var name: String
    var address: String?      // host[:port] for when Bonjour cannot reach it (a VPN); optional
    var at: String
}

enum TestMacStore {
    enum Side: String { case desk, station }     // my Mac (sends tests) / the Test Mac (runs them)

    /// `STEERIFY_TESTMAC_DIR=<dir>`: a test run keeps its pairing (key included) and jobs there, never in the Keychain.
    static let testDir = ProcessInfo.processInfo.environment["STEERIFY_TESTMAC_DIR"].flatMap { $0.isEmpty ? nil : $0 }
    static var dir: URL {
        let d = testDir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? ProjectStore.dir.appendingPathComponent("testmac", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return d
    }
    private static var file: URL { dir.appendingPathComponent("testmac.json") }

    private struct Saved: Codable { var me: String; var desk: TestMacPeer?; var station: TestMacPeer? }
    private static func load() -> Saved {
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) { return s }
        let s = Saved(me: UUID().uuidString, desk: nil, station: nil)
        save(s); return s
    }
    private static func save(_ s: Saved) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(s) { try? d.write(to: file, options: .atomic) }
    }

    /// This Mac's id (random, made once).
    static var me: String { load().me }
    static var myName: String {
        ProcessInfo.processInfo.environment["STEERIFY_TESTMAC_NAME"] ?? Host.current().localizedName ?? "Mac"
    }
    /// The Mac this one is paired with, seen from `side`: on my desk that is the Test Mac, on the Test Mac it is the desk.
    static func peer(_ side: Side) -> TestMacPeer? { side == .desk ? load().desk : load().station }

    static func set(_ side: Side, _ p: TestMacPeer?, key: SymmetricKey?) -> Bool {
        var s = load()
        let old = side == .desk ? s.desk : s.station
        if let old, old.id != p?.id || key != nil { deleteKey(side, old.id) }
        if let p, let key, !saveKey(side, p.id, key) { return false }
        if side == .desk { s.desk = p } else { s.station = p }
        save(s); return true
    }

    // The key goes through `security` like the other secrets (FeedbackInbox): rebuilt dev apps read it without a prompt.
    // The command is written to its stdin, so the key never shows in the process list.
    private static let service = "steerify-testmac"
    private static func account(_ side: Side, _ id: String) -> String { side.rawValue + "-" + id.filter { $0.isLetter || $0.isNumber || $0 == "-" } }

    static func key(_ side: Side) -> SymmetricKey? {
        guard let p = peer(side) else { return nil }
        let b64: String?
        if testDir != nil { b64 = try? String(contentsOf: dir.appendingPathComponent("key-" + account(side, p.id)), encoding: .utf8) }
        else { b64 = security(["find-generic-password", "-s", service, "-a", account(side, p.id), "-w"]) }
        guard let d = b64.flatMap({ Data(base64Encoded: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }), d.count == 32 else { return nil }
        return SymmetricKey(data: d)
    }
    private static func saveKey(_ side: Side, _ id: String, _ k: SymmetricKey) -> Bool {
        let b64 = k.withUnsafeBytes { Data($0).base64EncodedString() }
        if testDir != nil {
            return FileManager.default.createFile(atPath: dir.appendingPathComponent("key-" + account(side, id)).path, contents: Data(b64.utf8), attributes: [.posixPermissions: 0o600])
        }
        return security(["-i"], stdin: "add-generic-password -U -s \(service) -a \(account(side, id)) -w \(b64)\n") != nil
    }
    private static func deleteKey(_ side: Side, _ id: String) {
        if testDir != nil { try? FileManager.default.removeItem(at: dir.appendingPathComponent("key-" + account(side, id))); return }
        _ = security(["delete-generic-password", "-s", service, "-a", account(side, id)])
    }
    private static func security(_ args: [String], stdin: String? = nil) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security"); p.arguments = args
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = inp
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return nil }
        if let stdin { inp.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? inp.fileHandleForWriting.close()
        let d = out.fileHandleForReading.readDataToEndOfFile(); done.wait()
        return p.terminationStatus == 0 ? String(decoding: d, as: UTF8.self) : nil
    }
}

/// One side of the pairing conversation, as a state machine: feed it the other side's message, send what it returns.
/// No network and no clock in here, so scripts/test-mac-test.sh can play both sides (and an attacker) in memory.
struct TestMacPairing {
    enum Role: String { case desk, station }     // desk = where the code is typed, station = where it is shown
    enum Outcome { case send([String: Any]), done(TestMacPeer, SymmetricKey, last: [String: Any]?), failed(String) }

    static let digits = 6
    static func newCode() -> String { (0..<digits).map { _ in String(Int.random(in: 0...9)) }.joined() }   // SystemRandomNumberGenerator is cryptographic

    let role: Role
    private let code: [UInt8]
    private let my: (id: String, name: String)
    private let secret = Curve25519.KeyAgreement.PrivateKey()
    private var peer: (id: String, name: String, pub: Data)?
    private var round = 0
    private var nonce = Data()
    private var theirCommit: Data?
    private var key: SymmetricKey?

    init(role: Role, code: String, id: String, name: String) {
        self.role = role; my = (id, name)
        self.code = Array(code.filter(\.isNumber).utf8)
    }

    private var myPub: Data { secret.publicKey.rawRepresentation }
    /// Both public keys and names in one fixed order: what every proof is bound to.
    private var transcript: Data {
        guard let p = peer else { return Data() }
        let d = role == .desk ? (my.id, my.name, myPub) : (p.id, p.name, p.pub)
        let s = role == .desk ? (p.id, p.name, p.pub) : (my.id, my.name, myPub)
        var h = SHA256()
        for part in [Data("steerify-testmac-1".utf8), Data(d.0.utf8), Data(d.1.utf8), d.2, Data(s.0.utf8), Data(s.1.utf8), s.2] {
            var n = UInt32(part.count).bigEndian
            h.update(data: Data(bytes: &n, count: 4)); h.update(data: part)
        }
        return Data(h.finalize())
    }
    private func commitment(_ nonce: Data, by who: Role, digit: UInt8) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(who.rawValue.utf8) + Data([UInt8(round), digit]) + transcript, using: SymmetricKey(data: nonce)))
    }
    private static func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    private func proof(_ who: Role) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("confirm-" + who.rawValue).utf8) + transcript, using: key!))
    }
    private static func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The desk speaks first.
    func hello() -> [String: Any] { ["t": "hello", "id": my.id, "name": my.name, "pub": myPub.base64EncodedString()] }

    mutating func receive(_ m: [String: Any]) -> Outcome {
        func data(_ k: String) -> Data? { (m[k] as? String).flatMap { Data(base64Encoded: $0) } }
        let other: Role = role == .desk ? .station : .desk
        guard code.count == Self.digits else { return .failed("The code has 6 digits") }
        switch m["t"] as? String {
        case "hello" where peer == nil:
            guard let id = m["id"] as? String, !id.isEmpty, id.count <= 64, let name = m["name"] as? String, name.count <= 80,
                  let pub = data("pub"), pub.count == 32, pub != myPub,
                  let theirs = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: pub),
                  let shared = try? secret.sharedSecretFromKeyAgreement(with: theirs) else { return .failed("That is not a Test Mac") }
            peer = (id, name, pub)
            key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data("steerify-testmac-link".utf8), outputByteCount: 32)
            return .send(role == .station ? hello() : nextCommit())
        case "commit" where peer != nil && theirCommit == nil && round < Self.digits && data("c")?.count == 32:
            theirCommit = data("c")
            // The station commits only now; the desk, whose commitment is already out, opens it.
            return .send(role == .station ? nextCommit() : ["t": "open", "n": nonce.base64EncodedString()])
        case "open" where theirCommit != nil && data("n")?.count == 32:
            guard Self.same(commitment(data("n")!, by: other, digit: code[round]), theirCommit!) else { return .failed("wrong code") }
            theirCommit = nil
            if role == .station {
                let mine = nonce
                round += 1
                return .send(["t": "open", "n": mine.base64EncodedString()])
            }
            round += 1
            return .send(round < Self.digits ? nextCommit() : ["t": "confirm", "p": proof(.desk).base64EncodedString()])
        case "confirm" where round == Self.digits && peer != nil:
            guard let p = data("p"), Self.same(p, proof(other)) else { return .failed("wrong code") }
            let found = TestMacPeer(id: peer!.id, name: peer!.name, address: nil, at: ISO8601DateFormatter().string(from: Date()))
            return .done(found, key!, last: role == .station ? ["t": "confirm", "p": proof(.station).base64EncodedString()] : nil)
        case "failed": return .failed(m["why"] as? String == "wrong code" ? "wrong code" : "The other Mac stopped the pairing")
        default: return .failed("Unexpected answer while pairing")
        }
    }

    private mutating func nextCommit() -> [String: Any] {
        nonce = Self.random()
        return ["t": "commit", "c": commitment(nonce, by: role, digit: code[round]).base64EncodedString()]
    }
}
