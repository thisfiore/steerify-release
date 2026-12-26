import AppKit
import SwiftUI

// MARK: - Shared deck (request r261224-124414)
//
// Share on a deck's Review → the relay (relay/review.mjs, type "deck") keeps a copy of the decisions as you see them
// there (per page: the picture of your pick, what you blended in, your note, the options you passed on) and gives a
// link anyone can open and comment on: no account. Comments come back under the recap as advice; no pick moves.
// Same reviews.json as shared choices, key "deck:<id>". Confirm sends the final picks to a link that is on.

extension ChoiceReviews {
    static func deckKey(_ d: BoardDeck) -> String { "deck:" + d.id }

    /// A page's picture small enough for a deck of 12 on one link (JPEG, at most 1600 px wide).
    static func deckPicture(_ o: BoardOption, boardDir: String) -> [String: Any]? {
        guard let rel = o.shot ?? MockSnapshots.shared.picture(for: o, boardDir: boardDir) else { return nil }
        let path = rel.hasPrefix("/") ? rel : (boardDir as NSString).appendingPathComponent(rel)
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                    kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary),
              let jpg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return nil }
        return ["type": "image/jpeg", "data": jpg.base64EncodedString()]
    }

    @MainActor static func deckBody(_ deck: BoardDeck, board b: BoardStore, channel: String?) -> [String: Any] {
        func option(_ o: BoardOption, in d: BoardDecision, picture: Bool) -> [String: Any] {
            var x: [String: Any] = ["letter": DecisionCard.letter(o, in: d), "label": DecisionCard.name(o)]
            if picture {
                x["points"] = o.points
                if let img = deckPicture(o, boardDir: b.project.boardDir) { x["img"] = img }
            }
            return x
        }
        let pages: [[String: Any]] = b.pages(of: deck).map { d in
            let picked = b.deckPick(d), mix = b.deckMix(d)
            var x: [String: Any] = ["topic": d.topic, "title": d.title, "why": d.why]
            if let picked { x["pick"] = option(picked, in: d, picture: true); x["note"] = b.verdict(d.id).note }
            x["mix"] = mix.map { option($0, in: d, picture: true) }
            x["others"] = d.options.filter { $0 != picked && !mix.contains($0) }.map { option($0, in: d, picture: false) }
            return x
        }
        var out: [String: Any] = ["type": "deck", "project": b.project.name, "title": deck.title, "why": deck.why,
                                  "decided": b.deckSent(deck) != nil, "pages": pages]
        if let channel { out["channel"] = channel }
        return out
    }
}

extension BoardStore {
    /// The option picked on a page (nil: not picked, or answered with a note only).
    func deckPick(_ d: BoardDecision) -> BoardOption? {
        guard isDecided(d), let p = verdict(d.id).pickString else { return nil }
        return d.options.first { $0.id == p }
    }
}

@MainActor
extension AppModel {
    /// Share the deck's decisions, or send them as they are now to the same link. Copies the link unless `quiet`.
    func shareDeck(_ deck: BoardDeck, in p: Project, quiet: Bool = false, done: ((String?) -> Void)? = nil) {
        let R = ChoiceReviews.shared, key = ChoiceReviews.deckKey(deck)
        guard AppModel.mayWriteBoards || CommandLine.arguments.contains("--share-deck"), let base = ChoiceReviews.base(p) else { done?(nil); return }
        R.busy.insert(key)
        Task {
            let b = board(for: p)
            // Prototypes are drawn into pictures in the background: wait for the picked ones (up to 10 s).
            let shown = b.pages(of: deck).flatMap { d in [b.deckPick(d)].compactMap { $0 } + b.deckMix(d) }
            for _ in 0..<20 {
                if !shown.contains(where: { $0.shot == nil && MockSnapshots.shared.picture(for: $0, boardDir: p.boardDir) == nil }) { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            let body = ChoiceReviews.deckBody(deck, board: b, channel: RelayConfig.of(p)?.channel)
            let old = R.share(p.boardDir, key)
            var link: String? = nil, last: (Int, [String: Any])? = nil
            if let old, old.open, let (code, o) = await ChoiceReviews.call("PUT", base.appendingPathComponent("v1/review/\(old.id)"), secret: old.secret, json: body), code == 200 {
                var s = old; s.rev = o["rev"] as? Int ?? old.rev + 1
                R.write(p.boardDir, key, s); link = old.url
            } else if !quiet {
                last = await ChoiceReviews.call("POST", base.appendingPathComponent("v1/review"), json: body)
                if let (code, o) = last, code == 200, let id = o["id"] as? String, let sec = o["secret"] as? String, let url = o["url"] as? String {
                    R.write(p.boardDir, key, ChoiceShare(id: id, secret: sec, url: url, at: AppModel.iso.string(from: Date()), open: true, rev: 1,
                                                         answers: old?.answers ?? [], seen: old?.seen ?? 0))
                    link = url
                }
            }
            R.busy.remove(key)
            if !quiet, !CommandLine.arguments.contains("--background") {
                if let link { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string) }
                else { _ = SteerifyMCP.call("notify", ["message": "Could not share the deck: " + ChoiceReviews.failure(last, test: true)], board: p.boardDir) }
            }
            done?(link)
        }
    }

    func stopSharingDeck(_ deck: BoardDeck, in p: Project) {
        let R = ChoiceReviews.shared, key = ChoiceReviews.deckKey(deck)
        guard var s = R.share(p.boardDir, key), let base = ChoiceReviews.base(p) else { return }
        s.open = false
        R.write(p.boardDir, key, s)
        Task { _ = await ChoiceReviews.call("DELETE", base.appendingPathComponent("v1/review/\(s.id)"), secret: s.secret) }
    }

    func markDeckCommentsSeen(_ deck: BoardDeck, in p: Project) {
        let R = ChoiceReviews.shared, key = ChoiceReviews.deckKey(deck)
        guard var s = R.share(p.boardDir, key), s.seen != s.answers.count else { return }
        s.seen = s.answers.count
        R.write(p.boardDir, key, s)
    }

    /// Test hook: `--share-deck <deck id>` (+ STEERIFY_RELAY_URL at a local relay): share it, print the link, fetch
    /// the comments once, print them, quit.
    func shareDeckTestHook() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--share-deck"), i + 1 < a.count else { return }
        let log = { (s: String) in FileHandle.standardError.write("[share-deck] \(s)\n".data(using: .utf8)!) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let p = self.project, let deck = self.board(for: p).deck(a[i + 1]) else { log("no deck"); exit(1) }
            self.shareDeck(deck, in: p) { link in
                log("link \(link ?? "none")")
                self.syncReviews(force: true) {
                    let c = ChoiceReviews.shared.share(p.boardDir, ChoiceReviews.deckKey(deck))?.answers ?? []
                    log("comments \(c.count): " + c.map { "\($0.name) “\($0.note)”" }.joined(separator: " | "))
                    exit(0)
                }
            }
        }
    }
}

// MARK: - On the deck's Review and its card

/// "Share decisions" (copies the link) or, once shared: the link, the comment count, Copy / Update / Stop.
struct ShareDeckButton: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var R = ChoiceReviews.shared
    let deck: BoardDeck
    let project: Project
    @State private var copied = false
    @State private var menu = false

    var body: some View {
        let key = ChoiceReviews.deckKey(deck), s = R.share(project.boardDir, key)
        let on = s?.open == true, n = s?.answers.count ?? 0, busy = R.busy.contains(key)
        Button { if on { menu.toggle() } else { share() } } label: {
            HStack(spacing: 5) {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: on ? "link" : "person.2.wave.2").font(.system(size: S(10.5), weight: .semibold)) }
                Text(copied ? "Link copied" : on ? "Shared · \(n) comment\(n == 1 ? "" : "s")" : "Share decisions").font(.system(size: S(11.5), weight: .semibold))
                if let s, on, n > s.seen {
                    Text("\(n - s.seen) NEW").font(Brand.label(8)).tracking(0.6).padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Brand.amber)).foregroundStyle(Color(hex: 0x1a1200))
                }
            }
            .foregroundStyle(on ? Brand.blue : Brand.cream)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().stroke(on ? Brand.blue.opacity(0.5) : Brand.line2))
            .fixedSize()
        }
        .buttonStyle(.plain).pointerStyle(.link).disabled(busy)
        .help(on ? "Anyone with the link sees these decisions and can comment" : "Copy a link for teammates: your picks with their pictures and your notes. They can comment, no account.")
        .popover(isPresented: $menu, arrowEdge: .bottom) { panel(s).padding(12) }
    }

    private func share() {
        model.shareDeck(deck, in: project) { link in
            guard link != nil else { return }
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        }
    }

    @ViewBuilder private func panel(_ s: ChoiceShare?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SHARED DECISIONS").font(Brand.label(8.5)).tracking(0.8).foregroundStyle(Brand.blue)
            if let s {
                Text(s.url).font(.system(size: S(11.5), design: .monospaced)).foregroundStyle(Brand.cream).textSelection(.enabled).lineLimit(1)
                Text("Anyone with the link sees your picks, their pictures and your notes, and can comment.")
                    .font(.system(size: S(11))).foregroundStyle(Brand.mute).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Copy link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.url, forType: .string); menu = false }
                    Button("Open") { if let u = URL(string: s.url) { NSWorkspace.shared.open(u) }; menu = false }
                    Button("Update it") { menu = false; share() }.help("Send your picks as they are now: same link, comments kept")
                    Spacer()
                    Button("Stop sharing") { model.stopSharingDeck(deck, in: project); menu = false }.foregroundStyle(Brand.red)
                }.buttonStyle(SteerButton()).font(.system(size: S(11.5)))
            }
        }.frame(width: S(380), alignment: .leading)
    }
}

/// What teammates wrote on the shared link, on the deck's Review.
struct DeckComments: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var R = ChoiceReviews.shared
    let deck: BoardDeck
    let project: Project
    var body: some View {
        if let s = R.share(project.boardDir, ChoiceReviews.deckKey(deck)), !s.answers.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("COMMENTS · \(s.answers.count)").font(Brand.label(9)).tracking(0.8).foregroundStyle(Brand.blue)
                ForEach(s.answers) { a in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(a.name).font(.system(size: S(12), weight: .semibold)).foregroundStyle(Brand.cream)
                        Text(a.note).font(.system(size: S(12))).foregroundStyle(Brand.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11).fill(Brand.blue.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Brand.blue.opacity(0.3)))
            .onAppear { model.markDeckCommentsSeen(deck, in: project) }
        }
    }
}
