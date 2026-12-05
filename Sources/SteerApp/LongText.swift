import Foundation

// MARK: - Long text (a pasted log, a crash report): a file, never text in the box
//
// 2 Dec: a 9.9 MB paste in New request froze the app for minutes (every change read the whole text, on the main thread,
// and it would then have gone into requests.json and Claude's brief). A long piece becomes a text file attached to the
// request; whatever reads a request's words reads only its start.

enum LongText {
    /// A pasted piece longer than this becomes a file (bytes: constant time on Swift strings).
    static let pasteLimit = 8_000
    /// A whole request longer than this (the iPhone, many small pastes) is moved to a file when it is filed.
    static let requestLimit = 20_000
    /// What triage and the project guess read: the start says what it is about.
    static let readLimit = 4_000

    static func isLong(_ s: String) -> Bool { s.utf8.count > pasteLimit }
    static func start(_ s: String, _ n: Int = readLimit) -> String { s.utf8.count <= n ? s : String(s.prefix(n)) }
    /// The first line that says something, for a request with no words of its own.
    static func firstLine(_ s: String) -> String {
        let l = start(s).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return l.count > 100 ? String(l.prefix(97)) + "…" : l
    }

    /// The long piece that just landed in `old`, and `old` without it. Nil when what was added is short (typing).
    static func inserted(_ old: String, _ new: String) -> (piece: String, rest: String)? {
        guard new.utf8.count - old.utf8.count > pasteLimit else { return nil }
        let o = old.unicodeScalars, n = new.unicodeScalars
        var oi = o.startIndex, ni = n.startIndex
        while oi < o.endIndex, ni < n.endIndex, o[oi] == n[ni] { oi = o.index(after: oi); ni = n.index(after: ni) }
        var oe = o.endIndex, ne = n.endIndex
        while oe > oi, ne > ni, o[o.index(before: oe)] == n[n.index(before: ne)] { oe = o.index(before: oe); ne = n.index(before: ne) }
        return (String(n[ni..<ne]), String(o[..<oi]) + String(o[oe...]))
    }

    struct Piece: Identifiable, Equatable {
        let url: URL
        let first: String
        let bytes: Int
        var id: URL { url }
        var size: String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
    }

    /// Write it beside the dropped pictures; filing copies it into the board.
    static func save(_ s: String) -> Piece? {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Steerify/drops", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent("Pasted \(UUID().uuidString.prefix(8)).txt")
        guard (try? s.write(to: u, atomically: true, encoding: .utf8)) != nil else { return nil }
        return Piece(url: u, first: firstLine(s), bytes: s.utf8.count)
    }
}
