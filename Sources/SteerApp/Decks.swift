import SwiftUI
import AppKit

// MARK: - Decision decks (chapter "Decision decks: a presentation you choose inside")
//
// A deck is several choices of one feature as one presentation: board.json `decks[]` (id, title, topics → page ids),
// its pages are ordinary choices carrying `deck` + `topic` (ask_deck in MCP.swift, `deck` in board.mjs). You pick
// inside the deck, picks are saved as you go (decisions.json, per page), and the asking session hears nothing until
// you send the whole set: `choices["deck:<id>"] = {pick: "sent", at}`. Model: BoardDeck in Board.swift.

extension AppModel {
    /// Test hook: `--background --deck-answers` (a test copy with STEERIFY_WORKSPACES, scripts/deck-test.sh): print
    /// the answers that would go to a session for the first project, one ref per line, then quit. A page of a deck
    /// that is not sent yet must not be among them.
    func deckTestHook() {
        let a = CommandLine.arguments
        guard a.contains("--background"), a.contains("--deck-answers"), let p = projects.first else { return }
        // `--deck-inbox`: first take in what the iPhone left in the board's inbox (picks, a deck's Confirm), as the app
        // does on its own a few seconds after launch (PhoneInbox.swift).
        let inbox = a.contains("--deck-inbox")
        if inbox { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.syncPhoneInbox() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + (inbox ? 7 : 1.5)) { [weak self] in
            guard let self else { exit(1) }
            let b = self.board(for: p)
            // `--deck-send <id>`: press Send on that deck first (what Review › Send to Claude does).
            if let i = a.firstIndex(of: "--deck-send"), i + 1 < a.count, let d = b.deck(a[i + 1]) { b.sendDeck(d, note: "") }
            let refs = self.answers(p).map(\.ref).sorted()
            print("answers: " + (refs.isEmpty ? "none" : refs.joined(separator: " ")))
            var lines: [String] = []
            for d in b.decks {
                let n: Int = b.pages(of: d).count
                let state: String = b.deckSent(d) == nil ? "open" : "sent"
                lines.append("\(d.id)=\(n)p/\(state)")
            }
            print("decks: " + lines.joined(separator: " "))
            fflush(stdout)
            // The save runs off the main thread: leave it time to land before quitting.
            DispatchQueue.main.asyncAfter(deadline: .now() + (a.contains("--deck-send") || inbox ? 1.5 : 0)) { exit(0) }
        }
    }
}

// MARK: - The deck, full window (mockup decision-deck v2)
//
// One option at a time fills the window with its visual (a UI mockup, a logic scheme or a picture); the side column
// keeps the question, the options with pros and cons, Pick and the note. Topics and their progress stay on top.
// ↑ ↓ (or 1–4) show an option, ↩ picks it and moves on, B blends it into the pick, ← → change page; after the last page comes
// Review (always shown as the last step of the progress), where ↩ (or ⌘↩) confirms and hands Claude the whole set
// (request r261221-153522: one key carries you from the first page to Confirm).

struct DeckOpen: Identifiable {
    let id = UUID()
    let projectId: String
    let deck: String
    var page = 0
    var option = ""            // option id shown on the stage ("" = the pick, else the suggested one)
    var review = false
}

extension BoardStore {
    /// The options blended into a page's pick, in page order (never the pick itself, nothing before a pick).
    func deckMix(_ d: BoardDecision) -> [BoardOption] {
        guard isDecided(d), let p = verdict(d.id).pickString else { return [] }
        let ids = mix(d)
        return d.options.filter { $0.id != p && ids.contains($0.id) }
    }
    func deckPicked(_ d: BoardDeck) -> Int { pages(of: d).filter { isDecided($0) }.count }
    /// Where to reopen a deck: its first page without a pick, else Review.
    func deckResume(_ d: BoardDeck) -> DeckOpen {
        let ps = pages(of: d)
        if let i = ps.firstIndex(where: { !isDecided($0) }) { return DeckOpen(projectId: project.id, deck: d.id, page: i) }
        return DeckOpen(projectId: project.id, deck: d.id, page: max(0, ps.count - 1), review: true)
    }
}

struct DeckViewer: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var board: BoardStore
    @State var open: DeckOpen
    @State private var note = ""
    @State private var deckNote = ""
    @FocusState private var focused: Bool
    @FocusState private var noteFocused: Bool
    /// A note being pinned on a spot of the page's visual (⌘-click, or a tap on a scheme box), like on a choice or a test.
    @State private var spot: LiveNoteSpot?
    @State private var spotText = ""
    @FocusState private var spotFocused: Bool
    @ObservedObject private var snaps = MockSnapshots.shared
    /// The last ↩ that picked: a ↩ on Review within half a second of it is a double tap, not a confirm.
    @State private var lastPick = Date.distantPast
    /// The page whose pick just landed: the ✓ shows for a beat before the next page.
    @State private var landing: String?

    private var deck: BoardDeck? { board.deck(open.deck) }
    private var pages: [BoardDecision] { deck.map(board.pages) ?? [] }
    private var page: BoardDecision? { pages.indices.contains(open.page) ? pages[open.page] : nil }
    private func pick(_ d: BoardDecision) -> String? { board.isDecided(d) ? board.verdict(d.id).pickString : nil }
    /// The option on the stage: the one you asked for, else your pick, else the suggested one.
    private func shown(_ d: BoardDecision) -> BoardOption? {
        d.options.first { $0.id == open.option } ?? d.options.first { $0.id == pick(d) } ?? d.options.first { $0.rec } ?? d.options.first
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.94).ignoresSafeArea()
            if let deck {
                VStack(spacing: 0) {
                    top(deck)
                    Divider().overlay(Brand.line)
                    if open.review { review(deck) } else if let d = page { pageView(deck, d) }
                    Divider().overlay(Brand.line)
                    bottom(deck)
                }
                .background(Brand.bg)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line2))
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true; loadNote(); deckNote = board.verdict("deck:" + open.deck).note }
        .onChange(of: open.page) { _, _ in loadNote(); spot = nil }
        .onChange(of: open.option) { _, _ in spot = nil }
        .onKeyPress(.escape) {
            if spot != nil { spot = nil; focused = true } else if noteFocused || spotFocused { noteFocused = false; focused = true } else { close() }
            return .handled
        }
        .onKeyPress(.leftArrow) { if noteFocused || spotFocused { return .ignored }; step(-1); return .handled }
        .onKeyPress(.rightArrow) { if noteFocused || spotFocused { return .ignored }; step(1); return .handled }
        .onKeyPress(.upArrow) { showOption(-1) }
        .onKeyPress(.downArrow) { showOption(1) }
        .onKeyPress(characters: CharacterSet(charactersIn: "bB"), phases: .down) { _ in
            if noteFocused || spotFocused || open.review { return .ignored }
            guard let d = page, let o = shown(d), canBlend(d, o) else { return .ignored }
            toggleBlend(d, o); return .handled
        }
        .onKeyPress(.return, phases: [.down, .repeat]) { k in
            if spotFocused { return .ignored }
            if open.review {
                // Confirm on a fresh press only: never a held ↩, nor the second half of a double tap on the last page.
                guard !noteFocused, k.phase == .down, let deck, board.deckSent(deck) == nil, board.deckPicked(deck) > 0,
                      Date().timeIntervalSince(lastPick) > 0.5 else { return noteFocused ? .ignored : .handled }
                send(deck); return .handled
            }
            if noteFocused { return .ignored }
            if let d = page, let o = shown(d) { pickAndGo(d, o) }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "1234")) { k in
            if noteFocused || spotFocused || open.review { return .ignored }
            guard let d = page, let n = Int(k.characters), d.options.indices.contains(n - 1) else { return .ignored }
            open.option = d.options[n - 1].id; return .handled
        }
    }

    // MARK: Top: the deck and its progress, per topic

    private func top(_ deck: BoardDeck) -> some View {
        let picked = board.deckPicked(deck), total = pages.count
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(deck.title).font(.system(size: S(15), weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text("Deck from Claude · \(total) choices in \(deck.topics.count) topic\(deck.topics.count == 1 ? "" : "s")")
                    .font(.system(size: S(11.5))).foregroundStyle(Brand.mute).lineLimit(1)
            }
            Spacer(minLength: 12)
            DeckProgress(board: board, deck: deck, current: open.review ? nil : page?.id, reviewStep: true, onReview: open.review) { id in
                if id == DeckProgress.review { saveNote(); open.review = true; focused = true } else { go(to: id) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(picked)").font(.system(size: S(20), weight: .bold)).foregroundStyle(.white)
                Text("OF \(total) PICKED").font(Brand.label(11)).tracking(0.6).foregroundStyle(picked == total ? Brand.green : Brand.amber)
            }
            .fixedSize()
            Button(open.review ? "Back to pages" : "Review") { saveNote(); open.review.toggle(); focused = true }
                .buttonStyle(SteerButton()).foregroundStyle(open.review ? Brand.amber : Brand.cream)
            Button { close() } label: { Image(systemName: "xmark") }.buttonStyle(SteerButton()).foregroundStyle(Brand.cream).help("Close (Esc): your picks are saved")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    // MARK: A page: the option's visual, big, and the question beside it

    private func pageView(_ deck: BoardDeck, _ d: BoardDecision) -> some View {
        HStack(spacing: 0) {
            if let o = shown(d) { stage(d, o).padding(.leading, 16).padding(.vertical, 14) }
            side(deck, d).frame(width: S(322))
        }
    }

    private func stage(_ d: BoardDecision, _ o: BoardOption) -> some View {
        let mine = pick(d) == o.id
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                DeckLetter(text: DecisionCard.letter(o, in: d), filled: mine)
                Text(DecisionCard.name(o)).font(.system(size: S(14), weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                DeckKind(option: o)
                Spacer()
                Text("⌘-click to pin a note").font(.system(size: S(11))).foregroundStyle(Brand.mute)
                if o.proto != nil {
                    Button("Open it live") { model.choiceLive = ChoiceLiveOpen(projectId: board.project.id, decision: d.id, option: o.id) }
                        .buttonStyle(SteerButton()).foregroundStyle(Brand.cream).help("The same screen alone: click through it, pin notes on it")
                }
            }
            .padding(.horizontal, 12).frame(height: S(38))
            Divider().overlay(Brand.line)
            GeometryReader { g in
                let area = pinArea(o, in: g.size)
                ZStack(alignment: .topLeading) {
                    if let p = o.proto {
                        ChoiceLiveWeb(dir: board.project.boardDir, url: p + (p.contains("?") ? "&" : "?") + "bare", onNote: ask).id(p)
                    } else if let s = o.shot {
                        BoardImage(dir: board.project.boardDir, path: s, height: g.size.height, fit: true, still: true)
                        // ⌘-click on the picture pins a note there (the picture has nothing else to click).
                        Color.clear.contentShape(Rectangle())
                            .frame(width: area.width, height: area.height).offset(x: area.minX, y: area.minY)
                            .onTapGesture { loc in
                                guard NSEvent.modifierFlags.contains(.command) else { return }
                                ask(LiveNoteSpot(x: min(max(loc.x / area.width, 0), 1), y: min(max(loc.y / area.height, 0), 1), label: ""))
                            }
                    } else {
                        MockView(dir: board.project.boardDir, option: o, onNote: ask).id(o.id)
                    }
                    notesLayer(d, o, area: area, size: g.size)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Brand.bg)
        }
        .background(Brand.panel)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(mine ? Brand.amber : Brand.line2, lineWidth: mine ? 1.5 : 1))
    }

    private func side(_ deck: BoardDeck, _ d: BoardDecision) -> some View {
        let topic = deck.topics.first { $0.pages.contains(d.id) }
        let n = (topic?.pages.firstIndex(of: d.id) ?? 0) + 1, of = topic?.pages.count ?? 1
        let o = shown(d), mix = board.deckMix(d)
        let blend = mix.map { " + " + DecisionCard.letter($0, in: d) }.joined()
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(d.topic.uppercased()) · CHOICE \(n) OF \(of)").font(Brand.label(10)).tracking(1).foregroundStyle(Brand.amber)
            Text(d.title).font(.system(size: S(19), weight: .bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            if !d.why.isEmpty {
                Text(BoardText.plain(d.why)).font(.system(size: S(12.5))).foregroundStyle(Brand.mute).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 7) {
                ForEach(d.options) { x in
                    DeckOptionRow(d: d, o: x, viewing: x.id == o?.id, picked: pick(d) == x.id, blended: mix.contains(x),
                                  blend: canBlend(d, x) ? { toggleBlend(d, x) } : nil) { open.option = x.id; noteFocused = false; focused = true }
                }
            }
            .padding(.top, 2)
            if let o {
                let mine = pick(d) == o.id
                PixelCTA(title: mine ? "Your pick: \(DecisionCard.letter(o, in: d))\(blend)" : "Pick \(DecisionCard.letter(o, in: d))",
                         icon: mine ? "check" : "choice", shortcut: "↩", fullWidth: true, selected: mine) { pickAndGo(d, o) }
                Text(nextHint(d)).font(.system(size: S(11.5))).foregroundStyle(last(d) ? Brand.amber : Brand.mute)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField(mix.isEmpty ? "Note (optional)" : "What to take from \(mix.map { DecisionCard.letter($0, in: d) }.joined(separator: " and "))?", text: $note, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: S(12.5))).lineLimit(1...4)
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Brand.panel2))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Brand.line2))
                .focused($noteFocused)
            pinnedList(d)
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    /// Notes pinned on this page, per option: the same notes as on a choice or a test, shown where you pick.
    @ViewBuilder private func pinnedList(_ d: BoardDecision) -> some View {
        let all = board.pins("choice:" + d.id)
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("PINNED NOTES · \(all.count)").font(Brand.label(9)).tracking(0.8).foregroundStyle(Brand.amber)
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(all.enumerated()), id: \.offset) { _, p in
                            let o = d.options.first { $0.id == p.opt || $0.proto == p.img || $0.shot == p.img }
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if let o { DeckLetter(text: DecisionCard.letter(o, in: d), small: true) }
                                Text(p.note).font(.system(size: S(12))).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button { board.editPins("choice:" + d.id) { l in l.removeAll { ($0["img"] as? String) == p.img && ($0["x"] as? Double) == p.x && ($0["y"] as? Double) == p.y } } } label: {
                                    Image(systemName: "xmark").font(.system(size: S(9), weight: .bold))
                                }
                                .buttonStyle(.plain).foregroundStyle(Brand.mute).help("Remove this note")
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { if let o { open.option = o.id } }
                        }
                    }
                }
                .frame(maxHeight: S(160))
            }
        }
    }

    // MARK: Notes pinned on the page's visual (as on a choice's live prototype, ChoiceLive.swift)

    /// The image a pin is saved on: the option's prototype, its picture, or its drawn mockup's snapshot.
    private func pinImg(_ o: BoardOption) -> String {
        _ = snaps.version
        return o.proto ?? o.shot ?? MockSnapshots.shared.picture(for: o, boardDir: board.project.boardDir) ?? "mock:" + o.id
    }
    /// Where pins sit on the stage: the fitted picture for a shot, else the whole stage.
    private func pinArea(_ o: BoardOption, in size: CGSize) -> CGRect {
        guard o.proto == nil, let s = o.shot,
              let im = NSImage(contentsOfFile: (board.project.boardDir as NSString).appendingPathComponent(s)), im.size.width > 0, im.size.height > 0
        else { return CGRect(origin: .zero, size: size) }
        let k = min(size.width / im.size.width, size.height / im.size.height)
        let w = im.size.width * k, h = im.size.height * k
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
    private func ask(_ s: LiveNoteSpot) { spot = s; spotText = ""; spotFocused = true }

    @ViewBuilder private func notesLayer(_ d: BoardDecision, _ o: BoardOption, area: CGRect, size: CGSize) -> some View {
        let img = pinImg(o)
        let pins = board.pins("choice:" + d.id).filter { $0.img == img }
        ForEach(Array(pins.enumerated()), id: \.offset) { i, p in
            pinMark(i + 1).position(x: area.minX + p.x * area.width, y: area.minY + p.y * area.height).help(p.note)
        }
        if let s = spot {
            let px = area.minX + s.x * area.width, py = area.minY + s.y * area.height
            pinMark(pins.count + 1, live: true).position(x: px, y: py)
            spotEditor(d, o, s)
                .frame(width: S(300))
                .position(x: min(max(px + S(165), S(160)), size.width - S(160)), y: min(max(py + S(60), S(60)), size.height - S(70)))
        }
    }

    private func pinMark(_ n: Int, live: Bool = false) -> some View {
        Text("\(n)").font(.system(size: S(10.5), weight: .heavy)).foregroundStyle(Color(hex: 0x1a1204))
            .frame(width: S(20), height: S(20)).background(Circle().fill(Brand.amber))
            .overlay(Circle().stroke(Brand.amber.opacity(live ? 0.9 : 0.35), lineWidth: live ? 4 : 3).padding(-2))
            .allowsHitTesting(false)
    }

    private func spotEditor(_ d: BoardDecision, _ o: BoardOption, _ s: LiveNoteSpot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(s.label.isEmpty ? "NOTE HERE · OPTION \(DecisionCard.letter(o, in: d))" : "NOTE ON “\(s.label.uppercased())”")
                .font(Brand.label(8.5)).tracking(0.7).foregroundStyle(Brand.amber).lineLimit(1)
            TextField("What should change?", text: $spotText, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: S(12.5))).lineLimit(1...4)
                .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(Brand.panel2))
                .focused($spotFocused)
                .onSubmit { saveSpot(d, o) }
            HStack {
                Button("Save note") { saveSpot(d, o) }.disabled(spotText.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel") { spot = nil; focused = true }.foregroundStyle(Brand.mute)
                Spacer()
                Text("⏎").font(.system(size: S(10), design: .monospaced)).foregroundStyle(Brand.mute)
            }
            .buttonStyle(SteerButton()).font(.system(size: S(11.5)))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Brand.panel.opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.amber.opacity(0.6)))
        .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
    }

    private func saveSpot(_ d: BoardDecision, _ o: BoardOption) {
        let t = spotText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let s = spot, !t.isEmpty else { return }
        board.addPin("choice:" + d.id, img: pinImg(o), x: s.x, y: s.y, note: s.label.isEmpty ? t : "On “\(s.label)”: " + t, option: o.id)
        spot = nil; spotText = ""; focused = true
    }

    // MARK: Review: every pick, then one Send

    private func review(_ deck: BoardDeck) -> some View {
        let picked = board.deckPicked(deck), total = pages.count
        let sent = board.deckSent(deck)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                Text(picked == total ? "REVIEW · ALL \(total) PICKED" : "REVIEW · \(picked) OF \(total) PICKED")
                    .font(Brand.label(10)).tracking(1).foregroundStyle(picked == total ? Brand.green : Brand.amber)
                Text(sent == nil ? "Your picks, before Claude gets them" : "What you decided").font(.system(size: S(22), weight: .bold)).foregroundStyle(.white)
            }
            Spacer()
            if picked > 0 { ShareDeckButton(deck: deck, project: board.project) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if Self.isGallery(deck.topics.map(\.pages.count)) { reviewGallery(deck) }
                    else { ForEach(deck.topics, id: \.name) { t in reviewTopic(t) } }
                    DeckComments(deck: deck, project: board.project)
                }
            }
            sendBar(deck, picked: picked, total: total, sent: sent)
        }
        .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Every topic has just one choice: one gallery for the whole deck, instead of a row per topic with one card in it.
    static func isGallery(_ pagesPerTopic: [Int]) -> Bool { pagesPerTopic.count > 1 && pagesPerTopic.allSatisfy { $0 == 1 } }
    /// Columns that fill the width: 2, 3 and 4 in one row, 5–6 in rows of 3, more in rows of 4.
    static func galleryColumns(_ n: Int) -> Int { n <= 4 ? max(1, n) : n <= 6 ? 3 : 4 }

    private func reviewGallery(_ deck: BoardDeck) -> some View {
        let cards = deck.topics.compactMap { t in pages.first { $0.id == t.pages.first }.map { (t.name, $0) } }
        let columns = Self.galleryColumns(cards.count)
        // Wider cards get a taller picture, so it is not cut to a strip.
        let picture: CGFloat = columns <= 2 ? 300 : columns == 3 ? 240 : 180
        return LazyVGrid(columns: reviewColumns(columns), spacing: 18) {
            ForEach(cards, id: \.1.id) { name, d in
                VStack(alignment: .leading, spacing: 8) {
                    topicHeader(name, done: board.isDecided(d))
                    reviewCard(d, picture: picture)
                }
            }
        }
    }

    private func reviewTopic(_ t: BoardDeck.Topic) -> some View {
        let ps = t.pages.compactMap { id in pages.first { $0.id == id } }
        let done = ps.filter { board.isDecided($0) }.count
        return VStack(alignment: .leading, spacing: 8) {
            topicHeader(t.name, done: done == ps.count, count: "\(done) / \(ps.count)")
            LazyVGrid(columns: reviewColumns(ps.count == 4 ? 4 : 3), spacing: 12) {
                ForEach(ps) { d in reviewCard(d) }
            }
        }
    }

    private func reviewColumns(_ n: Int) -> [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: n) }

    private func topicHeader(_ name: String, done: Bool, count: String? = nil) -> some View {
        HStack(spacing: 8) {
            Text((done ? "✓ " : "") + name.uppercased()).font(Brand.label(10)).tracking(0.9).lineLimit(1).help(name)
            if let count { Text(count).font(Brand.label(10)) }
            Rectangle().fill(Brand.line).frame(height: 1)
        }
        .foregroundStyle(done ? Brand.green : Brand.amber)
    }

    /// One decision in the recap: the picture of your pick (what you blended in beside it), then its name and your note.
    /// Not picked yet = the suggested option, faded. A click opens the page.
    private func reviewCard(_ d: BoardDecision, picture: CGFloat = 180) -> some View {
        _ = snaps.version
        let o = d.options.first { $0.id == pick(d) }, mix = board.deckMix(d)
        let shownOption = o ?? d.options.first { $0.rec } ?? d.options.first
        let n = board.verdict(d.id).note, noteOnly = o == nil && board.isDecided(d)
        let pinned = board.pins("choice:" + d.id).count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                if let x = shownOption { reviewPicture(d, x, color: Brand.amber).opacity(o == nil ? 0.35 : 1) }
                if !mix.isEmpty {
                    VStack(spacing: 2) { ForEach(mix) { m in reviewPicture(d, m, color: Brand.blue) } }
                        .frame(width: S(110))
                }
            }
            .frame(height: S(picture)).clipped()
            VStack(alignment: .leading, spacing: 4) {
                Text(d.title).font(.system(size: S(12))).foregroundStyle(Brand.mute).lineLimit(1).help(d.title)
                HStack(spacing: 7) {
                    Text(o.map(DecisionCard.name) ?? (noteOnly ? "Answered with a note" : "Not picked yet"))
                        .font(.system(size: S(13.5), weight: .semibold)).foregroundStyle(o == nil && !noteOnly ? Brand.amber : .white).lineLimit(1)
                    Spacer(minLength: 6)
                    Button(o == nil ? "Pick" : "Change") { go(to: d.id) }.buttonStyle(.link).pointerStyle(.link).font(.system(size: S(12)))
                }
                ForEach(mix) { m in
                    Text("+ " + DecisionCard.name(m)).font(.system(size: S(12), weight: .semibold)).foregroundStyle(Brand.blue).lineLimit(1)
                }
                if !n.isEmpty { Text("“\(n)”").font(.system(size: S(11.5))).italic().foregroundStyle(Brand.cream).lineLimit(2).help(n) }
                if pinned > 0 { Text("● \(pinned) pinned note\(pinned == 1 ? "" : "s")").font(.system(size: S(11))).foregroundStyle(Brand.amber) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .background(Brand.panel)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(o == nil && !noteOnly ? Brand.amber.opacity(0.6) : Brand.line))
    }

    private func reviewPicture(_ d: BoardDecision, _ o: BoardOption, color: Color) -> some View {
        let img = o.shot ?? MockSnapshots.shared.picture(for: o, boardDir: board.project.boardDir)
        return GeometryReader { g in
            if let img {
                BoardImage(dir: board.project.boardDir, path: img, height: g.size.height, onOpen: { go(to: d.id) }, openLabel: "Open the page", pinHint: false)
            } else {
                Rectangle().fill(Brand.panel2).overlay { ProgressView().controlSize(.small) }
            }
        }
        .overlay(alignment: .topLeading) { DeckLetter(text: DecisionCard.letter(o, in: d), filled: pick(d) != nil, small: true, color: color).padding(6) }
    }

    private func sendBar(_ deck: BoardDeck, picked: Int, total: Int, sent: String?) -> some View {
        let notes = pages.filter { board.isDecided($0) && !board.verdict($0.id).note.isEmpty }.count
            + pages.reduce(0) { $0 + board.pins("choice:" + $1.id).count }
        let left = total - picked
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                if let sent {
                    Text("Confirmed · \(SessionChip.ago(sent))").font(.system(size: S(14), weight: .semibold)).foregroundStyle(.white)
                    Text("The session that asked builds from the whole set.").font(.system(size: S(11.5))).foregroundStyle(Brand.mute)
                } else {
                    Text(left == 0 ? "Confirm all \(total) picks" : "Confirm \(picked) pick\(picked == 1 ? "" : "s") · \(left) left open")
                        .font(.system(size: S(14), weight: .semibold)).foregroundStyle(.white)
                    TextField("Anything else for Claude (optional)", text: $deckNote)
                        .textFieldStyle(.plain).font(.system(size: S(12))).focused($noteFocused)
                        .onSubmit { if picked > 0 { send(deck) } }
                    Text("Claude gets \(picked) pick\(picked == 1 ? "" : "s") and \(notes) note\(notes == 1 ? "" : "s") when you confirm, nothing before.")
                        .font(.system(size: S(11.5))).foregroundStyle(Brand.mute)
                }
            }
            Spacer()
            if sent == nil {
                PixelCTA(title: "Confirm", icon: "check", shortcut: "↩") { send(deck) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(picked == 0).opacity(picked == 0 ? 0.4 : 1)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 11).fill(Brand.amber.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Brand.amber.opacity(0.5)))
    }

    // MARK: Bottom: where you are, the keys

    private func bottom(_ deck: BoardDeck) -> some View {
        let i = open.page
        return HStack(spacing: 12) {
            if open.review {
                Button("← \(pages.last?.title ?? "Pages")") { open.review = false; open.page = max(0, pages.count - 1); focused = true }.buttonStyle(SteerButton())
                Spacer()
                Text(board.deckSent(deck) == nil ? "Nothing goes to Claude until you confirm · you can still change any pick" : "Confirmed · a pick you change now reaches Claude at once")
                    .font(.system(size: S(12))).foregroundStyle(Brand.mute)
            } else {
                if i > 0 { Button("← \(pages[i - 1].title)") { step(-1) }.buttonStyle(SteerButton()).lineLimit(1) }
                DeckKeys()
                Spacer()
                Text("Nothing goes to Claude until you confirm").font(.system(size: S(12))).foregroundStyle(Brand.mute)
                Button(i + 1 < pages.count ? "Next: \(pages[i + 1].title) →" : "Last step: Review & confirm →") { step(1) }
                    .buttonStyle(SteerButton()).foregroundStyle(page.map { pick($0) != nil } == true || i + 1 >= pages.count ? Brand.amber : Brand.cream).lineLimit(1)
            }
        }
        .foregroundStyle(Brand.cream)
        .padding(.horizontal, 16).frame(height: S(50))
    }

    // MARK: Doing

    private func loadNote() { note = page.map { board.verdict($0.id).note } ?? "" }
    /// A note typed on a page that already has a pick is kept when you leave the page.
    private func saveNote() {
        guard let d = page, pick(d) != nil, board.verdict(d.id).note != note else { return }
        board.setChoice(d, pick: nil, note: note)
    }
    private func choose(_ d: BoardDecision, _ o: BoardOption) {
        // Another pick keeps what was blended in, less the option that is now the pick itself (as on a choice).
        board.setChoice(d, pick: o.id, note: note, mix: board.deckMix(d).map(\.id).filter { $0 != o.id })
        open.option = o.id
    }
    /// ↩ / Pick: the option becomes the pick, the ✓ shows for a beat, then the next page (after the last one, Review).
    /// Picking the option that is already the pick just moves on.
    private func pickAndGo(_ d: BoardDecision, _ o: BoardOption) {
        if landing != nil { return }
        lastPick = Date()
        let again = pick(d) == o.id
        if !again { choose(d, o) }
        landing = d.id
        DispatchQueue.main.asyncAfter(deadline: .now() + (again ? 0 : 0.35)) {
            landing = nil
            guard page?.id == d.id, !open.review else { return }
            step(1); focused = true
        }
    }
    private func last(_ d: BoardDecision) -> Bool { pages.last?.id == d.id }
    /// Under Pick: where ↩ takes you, so the end of the deck is never a surprise.
    private func nextHint(_ d: BoardDecision) -> String {
        guard let i = pages.firstIndex(where: { $0.id == d.id }) else { return "" }
        if i + 1 < pages.count { return "↩ picks it and goes on to “\(pages[i + 1].title)”" }
        return "Last choice · ↩ picks it and opens Review, where you confirm all \(pages.count)"
    }
    /// An option can be blended in once the page has a pick, and it is not that pick (as on a choice, Decide.swift).
    private func canBlend(_ d: BoardDecision, _ o: BoardOption) -> Bool { !d.multi && pick(d) != nil && pick(d) != o.id }
    private func toggleBlend(_ d: BoardDecision, _ o: BoardOption) {
        guard canBlend(d, o) else { return }
        var ids = board.deckMix(d).map(\.id)
        if let i = ids.firstIndex(of: o.id) { ids.remove(at: i) } else { ids.append(o.id) }
        board.setChoice(d, pick: nil, note: note, mix: d.options.map(\.id).filter(ids.contains))
        // Blending from a row leaves the stage where it was.
        if open.option.isEmpty { open.option = shown(d)?.id ?? "" }
    }
    /// ↑ ↓: the option above / below on the stage, round again after the last one.
    private func showOption(_ by: Int) -> KeyPress.Result {
        if noteFocused || spotFocused || open.review { return .ignored }
        guard let d = page, let o = shown(d), let i = d.options.firstIndex(of: o) else { return .ignored }
        open.option = d.options[(i + by + d.options.count) % d.options.count].id
        return .handled
    }
    private func step(_ by: Int) {
        saveNote()
        if open.review { if by < 0 { open.review = false; open.page = max(0, pages.count - 1) }; return }
        let n = open.page + by
        if n >= pages.count { open.review = true; return }
        open.page = max(0, n); open.option = ""
    }
    private func go(to id: String) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        saveNote(); open.review = false; open.page = i; open.option = ""; focused = true
    }
    private func send(_ deck: BoardDeck) {
        board.sendDeck(deck, note: deckNote.trimmingCharacters(in: .whitespacesAndNewlines))
        let n = board.deckPicked(deck)
        // Already shared: teammates see the final picks on the same link.
        if ChoiceReviews.shared.share(board.project.boardDir, ChoiceReviews.deckKey(deck))?.open == true { model.shareDeck(deck, in: board.project, quiet: true) }
        model.showToast("Deck confirmed · \(n) pick\(n == 1 ? "" : "s")", projectId: board.project.id, ref: "deck:" + deck.id)
        close()
    }
    private func close() { saveNote(); model.deckOpen = nil }
}

// MARK: Pieces

/// Topics in a row, a segment per page: picked = filled, the page you are on = outlined, a whole topic = green.
struct DeckProgress: View {
    @ObservedObject var board: BoardStore
    let deck: BoardDeck
    var current: String? = nil
    var compact = false
    /// The deck viewer shows Review as the last step after the topics, so the end of the deck is visible from page 1.
    var reviewStep = false
    var onReview = false
    var onPage: ((String) -> Void)? = nil
    static let review = "__review"
    var body: some View {
        HStack(alignment: .top, spacing: compact ? 8 : 14) {
            ForEach(deck.topics, id: \.name) { t in topic(t) }
            if reviewStep { reviewMark }
        }
    }
    private var reviewMark: some View {
        let sent = board.deckSent(deck) != nil
        let c = sent ? Brand.green : onReview ? Brand.cream : Brand.mute
        return VStack(alignment: .leading, spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(sent ? Brand.green : onReview ? Brand.amber : .clear)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(sent || onReview ? .clear : Brand.line2, style: StrokeStyle(lineWidth: 1.2, dash: [3, 2])))
                .frame(width: S(34), height: S(7))
                .overlay(RoundedRectangle(cornerRadius: 3.5).stroke(Brand.cream, lineWidth: 1.5).padding(-2.5).opacity(onReview ? 1 : 0))
                .contentShape(Rectangle().inset(by: -4))
                .onTapGesture { onPage?(DeckProgress.review) }
            Text(sent ? "✓ CONFIRMED" : "REVIEW").font(Brand.label(9)).tracking(0.8).lineLimit(1).fixedSize().foregroundStyle(c)
        }
        .help("Last step: review every pick, then confirm")
    }
    private func topic(_ t: BoardDeck.Topic) -> some View {
        let done = t.pages.filter { id in board.decisions.first { $0.id == id }.map(board.isDecided) ?? false }
        let all = done.count == t.pages.count
        let here = current.map(t.pages.contains) ?? false
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                ForEach(t.pages, id: \.self) { id in
                    let on = done.contains(id)
                    RoundedRectangle(cornerRadius: 2).fill(on ? (all ? Brand.green : Brand.amber) : Brand.line2)
                        .frame(width: compact ? nil : S(34), height: S(7)).frame(maxWidth: compact ? .infinity : nil)
                        .overlay(RoundedRectangle(cornerRadius: 3.5).stroke(Brand.cream, lineWidth: 1.5).padding(-2.5).opacity(id == current ? 1 : 0))
                        .contentShape(Rectangle().inset(by: -4))
                        .onTapGesture { onPage?(id) }
                }
            }
            Text(all ? "✓ " + t.name.uppercased() : "\(t.name.uppercased()) \(done.count)/\(t.pages.count)")
                .font(Brand.label(9)).tracking(0.8).lineLimit(1).fixedSize()
                .foregroundStyle(all ? Brand.green : here ? Brand.cream : Brand.mute)
        }
    }
}

struct DeckLetter: View {
    let text: String; var filled = false; var small = false; var color = Brand.amber
    var body: some View {
        Text(text).font(.system(size: S(small ? 10 : 12), weight: .heavy, design: .monospaced))
            .foregroundStyle(filled ? Color(hex: 0x1a1200) : Brand.cream)
            .frame(width: S(small ? 18 : 22), height: S(small ? 18 : 22))
            .background(RoundedRectangle(cornerRadius: small ? 5 : 6).fill(filled ? color : .clear))
            .overlay(RoundedRectangle(cornerRadius: small ? 5 : 6).stroke(filled ? .clear : Brand.line2))
    }
}

/// What the option's visual is: a UI mockup, a logic scheme or a picture.
struct DeckKind: View {
    let option: BoardOption
    var body: some View {
        let scheme = option.scheme, picture = option.proto == nil && option.shot != nil
        let c = scheme ? Brand.green : picture ? Brand.cream : Brand.blue
        Text(scheme ? "LOGIC SCHEME" : picture ? "PICTURE" : "UI MOCKUP").font(Brand.label(9)).tracking(0.9).foregroundStyle(c)
            .padding(.horizontal, 7).padding(.vertical, 3).background(RoundedRectangle(cornerRadius: 4).fill(c.opacity(0.18))).fixedSize()
    }
}

private struct DeckOptionRow: View {
    let d: BoardDecision; let o: BoardOption; let viewing: Bool; let picked: Bool
    var blended = false
    /// nil = nothing to blend into yet (no pick on the page), or this is the pick.
    var blend: (() -> Void)? = nil
    let show: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                DeckLetter(text: DecisionCard.letter(o, in: d), filled: picked || blended, color: blended ? Brand.blue : Brand.amber)
                Text(DecisionCard.name(o)).font(.system(size: S(13.5), weight: .semibold)).foregroundStyle(.white).lineLimit(viewing ? 2 : 1)
                Spacer(minLength: 4)
                if picked { Image(systemName: "checkmark").font(.system(size: S(11), weight: .bold)).foregroundStyle(Brand.amber) }
            }
            if o.rec || blend != nil {
                HStack(spacing: 8) {
                    if o.rec { Pill(text: "suggested", color: Brand.amber) }
                    Spacer(minLength: 0)
                    if let blend {
                        Button(action: blend) {
                            Text(blended ? "✓ Blended in" : "+ Blend in").font(.system(size: S(11), weight: .semibold))
                                .foregroundStyle(blended ? Color.black : Brand.blue)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 9).fill(blended ? Brand.blue : .clear))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Brand.blue.opacity(0.7)))
                        }
                        .buttonStyle(SteerButton()).help("Take something from this option too; say what in the note (B)")
                    }
                }
            }
            if viewing {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(o.points, id: \.self) { p in
                        let pro = p.hasPrefix("✓"), con = p.hasPrefix("✕")
                        Text(p).font(.system(size: S(12))).foregroundStyle(pro ? Brand.green : con ? Brand.red : Brand.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(viewing ? Brand.panel2 : Brand.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(viewing ? Brand.cream : blended ? Brand.blue.opacity(0.8) : Brand.line, lineWidth: viewing ? 1.5 : 1))
        .contentShape(Rectangle()).onTapGesture(perform: show)
    }
}

private struct DeckKeys: View {
    var body: some View {
        HStack(spacing: 6) {
            key("↑ ↓"); Text("options")
            key("↩"); Text("pick & next")
            key("B"); Text("blend in")
            key("← →"); Text("pages")
        }
        .font(.system(size: S(12))).foregroundStyle(Brand.mute)
    }
    private func key(_ s: String) -> some View {
        Text(s).font(.system(size: S(10), weight: .bold, design: .monospaced)).foregroundStyle(Brand.cream)
            .padding(.horizontal, 5).padding(.vertical, 1).overlay(RoundedRectangle(cornerRadius: 4).stroke(Brand.line2))
    }
}

// MARK: - The deck on the Choices tab: one card, a tile per topic

struct DeckCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var board: BoardStore
    @ObservedObject private var snaps = MockSnapshots.shared
    let deck: BoardDeck
    var body: some View {
        let ps = board.pages(of: deck)
        let picked = board.deckPicked(deck), total = ps.count
        let sent = board.deckSent(deck)
        let resume = board.deckResume(deck)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Pill(text: "deck", color: Brand.amber)
                Text(deck.title).font(.system(size: S(17), weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(picked)").font(.system(size: S(18), weight: .bold)).foregroundStyle(.white)
                    Text("OF \(total) PICKED").font(Brand.label(10)).tracking(0.6).foregroundStyle(picked == total ? Brand.green : Brand.amber)
                }
                .fixedSize()
                if sent != nil { ShareDeckButton(deck: deck, project: board.project) }
                if sent != nil {
                    Button("Open the deck") { model.deckOpen = resume }.buttonStyle(SteerButton()).foregroundStyle(Brand.cream)
                } else {
                    PixelCTA(title: picked == 0 ? "Open the deck" : picked == total ? "Review and confirm" : "Continue the deck", small: true, icon: "choice") { model.deckOpen = resume }
                }
            }
            Text(subtitle(ps, total: total, sent: sent, resume: resume)).font(.system(size: S(11.5))).foregroundStyle(Brand.mute).lineLimit(1)
            HStack(alignment: .top, spacing: 10) {
                ForEach(deck.topics, id: \.name) { t in tile(t, ps) }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Brand.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(sent == nil ? Brand.amber : Brand.line))
    }
    private func subtitle(_ ps: [BoardDecision], total: Int, sent: String?, resume: DeckOpen) -> String {
        let base = "\(total) choices in \(deck.topics.count) topic\(deck.topics.count == 1 ? "" : "s") · opens full window"
        if let sent { return base + " · confirmed \(SessionChip.ago(sent))" }
        if resume.review { return base + " · all picked, not confirmed yet" }
        if board.deckPicked(deck) > 0, ps.indices.contains(resume.page) { return base + " · next: “\(ps[resume.page].title)”" }
        return base
    }
    private func tile(_ t: BoardDeck.Topic, _ all: [BoardDecision]) -> some View {
        let ps = t.pages.compactMap { id in all.first { $0.id == id } }
        let done = ps.filter { board.isDecided($0) }.count
        let whole = done == ps.count
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(t.name).font(.system(size: S(13), weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 4)
                Text((whole ? "✓ " : "") + "\(done) / \(ps.count)").font(Brand.label(10)).foregroundStyle(whole ? Brand.green : Brand.mute)
            }
            // A picture per page: your pick's visual, or the suggested one faded until you pick.
            HStack(spacing: 5) {
                ForEach(ps) { d in thumb(d, all) }
            }
            HStack(spacing: 3) {
                ForEach(ps) { d in
                    RoundedRectangle(cornerRadius: 2).fill(board.isDecided(d) ? (whole ? Brand.green : Brand.amber) : Brand.line2).frame(height: S(4))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(ps) { d in
                    let o = board.isDecided(d) ? d.options.first { $0.id == board.verdict(d.id).pickString } : nil
                    Text(o.map { DecisionCard.name($0) + board.deckMix(d).map { " + " + DecisionCard.letter($0, in: d) }.joined() } ?? "· " + d.title).font(.system(size: S(11.5)))
                        .foregroundStyle(o == nil ? Brand.mute : Brand.ink).lineLimit(1)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Brand.bg))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Brand.line))
        .contentShape(Rectangle())
        .onTapGesture { if let f = ps.first(where: { !board.isDecided($0) }) ?? ps.first, let i = all.firstIndex(where: { $0.id == f.id }) { model.deckOpen = DeckOpen(projectId: board.project.id, deck: deck.id, page: i) } }
    }

    private func thumb(_ d: BoardDecision, _ all: [BoardDecision]) -> some View {
        _ = snaps.version
        let mine = board.isDecided(d) ? d.options.first { $0.id == board.verdict(d.id).pickString } : nil
        let o = mine ?? d.options.first { $0.rec } ?? d.options.first
        let img = o.flatMap { $0.shot ?? MockSnapshots.shared.picture(for: $0, boardDir: board.project.boardDir) }
        let open = { if let i = all.firstIndex(where: { $0.id == d.id }) { model.deckOpen = DeckOpen(projectId: board.project.id, deck: deck.id, page: i) } }
        return ZStack(alignment: .topLeading) {
            if let img {
                // A click opens the deck on this page, never the file in Preview (request r261210-180747).
                BoardImage(dir: board.project.boardDir, path: img, height: S(86), onOpen: open, openLabel: "Open the deck", pinHint: false)
                    .opacity(mine == nil ? 0.4 : 1)
            } else {
                Rectangle().fill(Brand.panel2).frame(height: S(86))
            }
            if let o {
                DeckLetter(text: mine == nil ? "?" : DecisionCard.letter(o, in: d), filled: mine != nil, small: true).padding(4)
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(mine == nil ? Brand.line : Brand.amber.opacity(0.7)))
        .contentShape(Rectangle())
        .onTapGesture { open() }
        .help(d.title)
    }
}
