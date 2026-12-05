import Foundation

// MARK: - The logic scheme standard (chapter The core loop: "flows drawn from a small graph spec, one look")
//
// A choice option about how something works carries `scheme` (nodes, who acts, arrows, the key step) instead of
// hand-drawn boxes. ask_choice checks it, writes protos/<choice>.html (one section per option + today) drawn by the
// kit's scheme.js, and points each option's `proto` at it: same look everywhere, live in Steerify, notes on the boxes.

enum SchemeStandard {
    static let roles: Set<String> = ["you", "mac", "claude", "board", "user", "phone", "server", "other"]

    /// What is wrong with a spec, in plain words (empty = it meets the standard).
    static func problems(_ s: [String: Any], where w: String) -> [String] {
        var out: [String] = []
        let nodes = s["nodes"] as? [[String: Any]] ?? []
        let custom = Set((s["roles"] as? [String: Any] ?? [:]).keys)
        if !(2...10).contains(nodes.count) { out.append("\(w): 2–10 boxes (has \(nodes.count)); a bigger flow is two schemes") }
        var ids = Set<String>()
        for n in nodes {
            guard let id = n["id"] as? String, !id.isEmpty, let label = n["label"] as? String, !label.isEmpty else { out.append("\(w): every box needs id and label"); continue }
            if !ids.insert(id).inserted { out.append("\(w): box id \(id) twice") }
            if label.count > 26 { out.append("\(w): label too long (\(label.count) > 26): \"\(label.prefix(30))…\"") }
            if let sub = n["sub"] as? String, sub.count > 34 { out.append("\(w): sub too long (\(sub.count) > 34) on \(id)") }
            let who = n["who"] as? String ?? ""
            if !roles.contains(who) && !custom.contains(who) { out.append("\(w): who \"\(who)\" on \(id): use you | mac | claude | board | user | phone | server | other, or define it in roles") }
        }
        let edges: [(String, String)] = (s["edges"] as? [Any] ?? []).compactMap { e in
            if let a = e as? [Any], a.count >= 2, let f = a[0] as? String, let t = a[1] as? String { return (f, t) }
            if let o = e as? [String: Any], let f = o["from"] as? String, let t = o["to"] as? String { return (f, t) }
            return nil
        }
        if edges.isEmpty { out.append("\(w): no arrows (edges): a scheme shows how parts connect") }
        for (f, t) in edges where !ids.contains(f) || !ids.contains(t) { out.append("\(w): arrow \(f) → \(t) names a box that does not exist") }
        if let k = s["key"] as? String, !ids.contains(k) { out.append("\(w): key \(k) is not a box") }
        if let note = s["note"] as? String, note.count > 110 { out.append("\(w): note too long (\(note.count) > 110)") }
        return out
    }

    /// Options with `scheme` (and the decision's `schemeToday`): check them, write the page, point `proto` at it.
    /// Returns the problems when a spec does not meet the standard (nothing is written then).
    static func apply(_ d: inout [String: Any], board: String) -> String? {
        guard var opts = d["options"] as? [[String: Any]], let id = d["id"] as? String else { return nil }
        let today = d["schemeToday"] as? [String: Any]
        guard opts.contains(where: { $0["scheme"] is [String: Any] }) || today != nil else { return nil }
        var errs: [String] = []
        if let t = today { errs += problems(t, where: "today") }
        for o in opts { if let s = o["scheme"] as? [String: Any] { errs += problems(s, where: "option \(o["id"] ?? "?")") } }
        if !errs.isEmpty { return "The scheme does not meet the standard:\n- " + errs.joined(separator: "\n- ") }

        let title = d["title"] as? String ?? id
        func section(_ v: String, _ label: String, _ spec: [String: Any]) -> String {
            var s = spec
            if s["title"] == nil { s["title"] = v == "today" ? "Today" : label }
            let json = (try? JSONSerialization.data(withJSONObject: s, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let safe = json.replacingOccurrences(of: "</", with: "<\\/")
            return "<section data-v=\"\(v)\" data-label=\"\(attr(label))\"><script type=\"application/json\" data-scheme>\(safe)</script></section>"
        }
        var sections: [String] = []
        if let t = today { sections.append(section("today", "Today", t)) }
        for (i, o) in opts.enumerated() {
            guard let s = o["scheme"] as? [String: Any], let oid = o["id"] as? String else { continue }
            let label = "\(String(UnicodeScalar(65 + i)!)) · \(o["label"] as? String ?? oid)"
            sections.append(section(oid, label, s))
            opts[i]["proto"] = "protos/\(id).html?v=\(oid)"
            opts[i]["mock"] = nil
        }
        let fm = FileManager.default
        let protos = (board as NSString).appendingPathComponent("protos"), kit = (board as NSString).appendingPathComponent("kit")
        try? fm.createDirectory(atPath: protos, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: kit, withIntermediateDirectories: true)
        for f in ["scheme.js", "proto.js"] { installKitFile(f, into: kit) }
        let tokens = fm.fileExists(atPath: (kit as NSString).appendingPathComponent("tokens.css")) ? "<link rel=\"stylesheet\" href=\"../kit/tokens.css\">" : ""
        let html = """
            <!doctype html><html><head><meta charset="utf-8"><title>\(attr(title))</title>\(tokens)
            <!-- Generated by Steerify from the choice's scheme specs (scheme standard): edit the choice, not this file. -->
            </head><body data-w="1200" data-h="750" style="margin:0">
            \(sections.joined(separator: "\n"))
            <script src="../kit/scheme.js"></script><script src="../kit/proto.js"></script></body></html>
            """
        do { try html.write(toFile: (protos as NSString).appendingPathComponent("\(id).html"), atomically: true, encoding: .utf8) }
        catch { return "could not write protos/\(id).html" }
        d["options"] = opts
        return nil
    }

    /// The kit's own engine files (scheme.js, proto.js): from the app's bundled skill, else the installed skill.
    static func installKitFile(_ name: String, into kit: String) {
        let fm = FileManager.default
        let candidates = [Bundle.main.url(forResource: "kit", withExtension: nil, subdirectory: "skills/steerify")?.appendingPathComponent(name).path,
                          fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills/steerify/kit/\(name)").path].compactMap { $0 }
        guard let src = candidates.first(where: fm.fileExists), let data = fm.contents(atPath: src) else { return }
        let dst = (kit as NSString).appendingPathComponent(name)
        if fm.contents(atPath: dst) != data { try? data.write(to: URL(fileURLWithPath: dst), options: .atomic) }
    }

    private static func attr(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }
}

import SwiftUI

/// One point of an option, pros and cons the same way everywhere (chapter The core loop: "pros and cons on every
/// option"): "✓ …" green, "✕ …" red, anything else a quiet dot.
struct PointLine: View {
    let text: String
    var size: CGFloat = 12.5
    var body: some View {
        let pro = text.hasPrefix("✓"), con = text.hasPrefix("✕")
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(pro ? "✓" : con ? "✕" : "•").font(.system(size: S(size), weight: .bold))
                .foregroundStyle(pro ? Brand.green : con ? Brand.red : Brand.mute)
            Text(pro || con ? String(text.dropFirst()).trimmingCharacters(in: .whitespaces) : text)
                .font(.system(size: S(size))).foregroundStyle(Brand.ink.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
