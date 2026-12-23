import Foundation
import Network
import CryptoKit

// MARK: - Test Mac: the link between the two Macs (deck second-mac, page second-mac-link: directly, on your network)
//
// Two services, found with Bonjour:
//   _steerify-pair._tcp   only while the Test Mac shows its code; plain, carries the pairing talk (TestMacPairing.swift)
//   _steerify-test._tcp   once paired; TLS with the key both Macs made while pairing: nobody else can connect or read
// The desk connects, the Test Mac listens. No polling: Bonjour says when the other Mac is there, the system says when
// the connection is gone (keepalive), and nothing retries while it is not on the network.

/// One message: a small JSON header and, for pictures and film pieces, its bytes.
/// On the wire: [length of the rest: u32][length of the header: u32][header][bytes]
struct TestMacMessage {
    var head: [String: Any]
    var bytes = Data()
    init(_ type: String, _ more: [String: Any] = [:], bytes: Data = Data()) { head = more; head["t"] = type; self.bytes = bytes }
    init(head: [String: Any], bytes: Data = Data()) { self.head = head; self.bytes = bytes }
    var type: String { head["t"] as? String ?? "" }

    static let limit = 8 << 20        // files travel in 1 MB pieces, a live picture is far smaller
    func encoded() -> Data? {
        guard let h = try? JSONSerialization.data(withJSONObject: head), 4 + h.count + bytes.count <= Self.limit else { return nil }
        var out = Data(capacity: 8 + h.count + bytes.count)
        for n in [UInt32(4 + h.count + bytes.count), UInt32(h.count)] { withUnsafeBytes(of: n.bigEndian) { out.append(contentsOf: $0) } }
        out.append(h); out.append(bytes)
        return out
    }
    static func decode(_ body: Data) -> TestMacMessage? {
        guard body.count >= 4 else { return nil }
        let n = Int(uint32(body))
        guard n <= body.count - 4, let h = (try? JSONSerialization.jsonObject(with: body.dropFirst(4).prefix(n))) as? [String: Any] else { return nil }
        return TestMacMessage(head: h, bytes: Data(body.dropFirst(4 + n)))
    }
    static func uint32(_ d: Data) -> UInt32 { d.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }
}

/// A connection that speaks in TestMacMessages. Everything happens on the main queue.
final class TestMacWire {
    let c: NWConnection
    var onMessage: ((TestMacMessage) -> Void)?
    var onReady: (() -> Void)?
    var onEnd: ((String?) -> Void)?
    private var ended = false
    private(set) var ready = false

    init(_ c: NWConnection) { self.c = c }

    func start() {
        c.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .ready: self.ready = true; self.onReady?(); self.read()
            case .failed(let e): self.end(e.localizedDescription)
            case .waiting(let e): self.end(e.localizedDescription)      // not there: Bonjour tells when to try again
            case .cancelled: self.end(nil)
            default: break
            }
        }
        c.start(queue: .main)
    }
    private func end(_ why: String?) {
        guard !ended else { return }
        ended = true; ready = false
        c.cancel()
        onEnd?(why); onMessage = nil; onReady = nil; onEnd = nil
    }
    func close() { end(nil) }

    func send(_ m: TestMacMessage, then: (() -> Void)? = nil) {
        guard !ended, let d = m.encoded() else { return }
        c.send(content: d, completion: .contentProcessed { [weak self] e in
            if let e { self?.end(e.localizedDescription) } else { then?() }
        })
    }

    private func read() {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] d, _, done, e in
            guard let self, !self.ended else { return }
            guard let d, d.count == 4 else { return self.end(e?.localizedDescription) }
            let n = Int(TestMacMessage.uint32(d))
            guard n >= 4, n <= TestMacMessage.limit else { return self.end("unreadable message") }
            self.c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] d, _, _, e in
                guard let self, !self.ended else { return }
                guard let d, d.count == n, let m = TestMacMessage.decode(d) else { return self.end(e?.localizedDescription ?? "unreadable message") }
                self.onMessage?(m)
                self.read()
            }
        }
    }
}

enum TestMacNet {
    static let pairService = "_steerify-pair._tcp", testService = "_steerify-test._tcp"
    static let port: UInt16 = 47621          // tried first, so an address over a VPN keeps working; any free port otherwise

    /// `STEERIFY_TESTMAC_LOOPBACK=<port>`: test runs listen on this Mac only (127.0.0.1, port and port + 1), without
    /// Bonjour: nothing is announced on the network and macOS has nothing to ask.
    static let loopback = ProcessInfo.processInfo.environment["STEERIFY_TESTMAC_LOOPBACK"].flatMap(UInt16.init)

    private static func tcp() -> NWProtocolTCP.Options {
        let t = NWProtocolTCP.Options()
        t.enableKeepalive = true; t.keepaliveIdle = 20; t.keepaliveInterval = 10; t.keepaliveCount = 3
        t.connectionTimeout = 8; t.noDelay = true
        return t
    }
    /// nil key = the plain pairing talk.
    static func parameters(_ key: SymmetricKey?, listening: UInt16? = nil) -> NWParameters {
        var tls: NWProtocolTLS.Options?
        if let key {
            let o = NWProtocolTLS.Options()
            let k = key.withUnsafeBytes { DispatchData(bytes: $0) }, id = Data("steerify".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
            sec_protocol_options_add_pre_shared_key(o.securityProtocolOptions, k as __DispatchData, id as __DispatchData)
            sec_protocol_options_append_tls_ciphersuite(o.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
            sec_protocol_options_set_min_tls_protocol_version(o.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_max_tls_protocol_version(o.securityProtocolOptions, .TLSv12)     // Network.framework has PSK suites for 1.2
            tls = o
        }
        let p = NWParameters(tls: tls, tcp: tcp())
        p.includePeerToPeer = loopback == nil
        if loopback != nil, let listening { p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: listening)!); p.allowLocalEndpointReuse = true }
        return p
    }

    /// Listens and announces. `id` is the Bonjour name (this Mac's id); the readable name travels in the TXT record.
    static func listen(_ service: String, key: SymmetricKey?, failed: @escaping (String) -> Void, _ each: @escaping (TestMacWire) -> Void) -> NWListener? {
        let l: NWListener?
        if let lo = loopback { l = try? NWListener(using: parameters(key, listening: service == pairService ? lo + 1 : lo)) }
        else if key != nil { l = (try? NWListener(using: parameters(key), on: NWEndpoint.Port(rawValue: port)!)) ?? (try? NWListener(using: parameters(key))) }
        else { l = try? NWListener(using: parameters(nil)) }
        guard let l else { failed("This Mac could not open a port"); return nil }
        if loopback == nil {
            l.service = NWListener.Service(name: TestMacStore.me, type: service, txtRecord: NWTXTRecord(["name": TestMacStore.myName]))
        }
        l.newConnectionHandler = { each(TestMacWire($0)) }
        l.stateUpdateHandler = { s in if case .failed(let e) = s { failed(e.localizedDescription) } }
        l.start(queue: .main)
        return l
    }

    struct Found: Equatable { let id: String; let name: String; let endpoint: NWEndpoint }
    static func browse(_ service: String, _ change: @escaping ([Found]) -> Void) -> NWBrowser? {
        if let lo = loopback {
            DispatchQueue.main.async { change([Found(id: "loopback", name: "Studio", endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: service == pairService ? lo + 1 : lo)!))]) }
            return nil
        }
        let p = NWParameters(); p.includePeerToPeer = true
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: service, domain: nil), using: p)
        b.browseResultsChangedHandler = { r, _ in
            change(r.compactMap { x in
                guard case .service(let id, _, _, _) = x.endpoint, id != TestMacStore.me else { return nil }
                var name = id
                if case .bonjour(let t) = x.metadata, let n = t["name"], !n.isEmpty { name = n }
                return Found(id: id, name: name, endpoint: x.endpoint)
            }.sorted { $0.name < $1.name })
        }
        b.start(queue: .main)
        return b
    }

    /// "studio.tail1234.ts.net" or "100.64.0.7:47621" → where to connect.
    static func endpoint(_ address: String) -> NWEndpoint? {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !a.contains("/"), !a.contains(" ") else { return nil }
        let parts = a.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let p = UInt16(parts[1]), let port = NWEndpoint.Port(rawValue: p) { return .hostPort(host: .init(String(parts[0])), port: port) }
        return .hostPort(host: .init(a), port: NWEndpoint.Port(rawValue: port)!)
    }
}
