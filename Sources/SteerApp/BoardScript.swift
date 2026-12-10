import Foundation

/// `board.mjs`: the board's own way to add a draft chapter or a choice without the Steerify app, for Claude runs in
/// the cloud (choice cloud-board-intake, pick board-pr). Same writes as the MCP's add_chapter / ask_choice (MCP.swift,
/// SchemeStandard.swift): a cloud intake run calls it on a branch, opens a board-only PR, and the iPhone merges it.
/// Installed in a project's board by the one-click cloud setup (CloudRoutine.swift), next to deliver.mjs.
enum BoardScript {
    static let name = "board.mjs"

    /// Writes board.mjs into the board when it is missing or older. Returns true when it changed.
    @discardableResult
    static func install(_ boardDir: String) -> Bool {
        let path = (boardDir as NSString).appendingPathComponent(name)
        if FileManager.default.contents(atPath: path) == Data(source.utf8) { return false }
        return (try? source.write(toFile: path, atomically: true, encoding: .utf8)) != nil
    }

    static let source = #"""
    #!/usr/bin/env node
    // Steerify board helper for Claude runs without the Steerify app (Claude Code on the web, started from the iPhone).
    // Same writes as the app's MCP tools add_chapter, ask_choice and ask_deck. Keeps board.json's own indentation.
    //
    //   node .steerify/board.mjs chapter '{"name","objective","area"?,"request"?,"items":[{"text","kind"}],"requirements"?:[{"id","text"}]}'
    //   node .steerify/board.mjs choice  '{"id","title","why","from"?,"options":[{"id","label","rec"?,"pros":[],"cons":[],"points"?,
    //                                     "scheme"?:{nodes:[{id,label,sub?,who}],edges:[[from,to,label?]],key?,note?} | "mock"?:"<html>","simple"?}]}'
    //
    //   node .steerify/board.mjs deck    '{"id","title","why"?,"from"?,"pages":[{"topic","id"?,"title","why","options":[…as a choice…]}]}'
    //                                     2–12 pages; every option needs a visual shown full screen: scheme | proto | shot (no simple, no mock)
    //
    // kind: core | test | tutorial | enhancement | later. who: you | mac | claude | board | user | phone | server | other.
    // Every option needs a pro and a con and a picture: a scheme (how something works) or a mock (simple: true for yes/no).
    import fs from 'node:fs';
    import path from 'node:path';
    import { fileURLToPath } from 'node:url';

    const dir = path.dirname(fileURLToPath(import.meta.url));
    const [cmd, arg] = process.argv.slice(2);
    const fail = m => { console.error(m); process.exit(1) };
    if (!cmd || !arg) fail('usage: board.mjs chapter|choice|deck <json | file.json>');
    const a = JSON.parse(fs.existsSync(arg) ? fs.readFileSync(arg, 'utf8') : arg);
    const P = path.join(dir, 'board.json');
    const raw = fs.readFileSync(P, 'utf8'); const b = JSON.parse(raw);
    const indent = (raw.match(/\n( +)"/) || [, ' '])[1].length;
    const day = new Date().toISOString().slice(0, 10);
    const KINDS = ['core', 'test', 'tutorial', 'enhancement', 'later'];
    const WHO = ['you', 'mac', 'claude', 'board', 'user', 'phone', 'server', 'other'];
    let out;

    // The choice standard, for a choice and for every page of a deck: pros and cons, a picture, schemes drawn by the kit.
    function prepare(d, w = '') {
      const opts = d.options || [];
      if (!d.id || !d.title || opts.length < 2 || opts.length > 4) fail(w + 'needs id, title and 2–4 options');
      if (opts.filter(o => o.rec === true).length !== 1) fail(w + 'exactly one option needs rec: true');
      const missing = [];
      for (const o of opts) {
        o.points = [...(o.points || []), ...(o.pros || []).map(p => '✓ ' + p), ...(o.cons || []).map(c => '✕ ' + c)];
        delete o.pros; delete o.cons;
        if (!o.points.some(p => p.startsWith('✓')) || !o.points.some(p => p.startsWith('✕'))) missing.push(o.id);
        if (!o.scheme && !o.mock && !o.shot && !o.proto) missing.push(o.id + ' (no picture: scheme or mock)');
      }
      if (missing.length) fail(w + 'every option needs a pro, a con and a picture. Missing on: ' + missing.join(', '));
      // Schemes → protos/<id>.html, drawn by the kit (same file the app writes: SchemeStandard.swift).
      const schemes = opts.filter(o => o.scheme);
      if (schemes.length || d.schemeToday) {
        const bad = [];
        const check = (s, w) => {
          if (!Array.isArray(s.nodes) || s.nodes.length < 2) bad.push(w + ': 2+ nodes');
          for (const n of s.nodes || []) { if (!n.id || !n.label) bad.push(w + ': node id + label'); if (n.label && n.label.length > 26) bad.push(w + ': label ≤ 26 chars: ' + n.label); if (n.who && !WHO.includes(n.who)) bad.push(w + ': who ' + n.who) }
          for (const e of s.edges || []) if (!(s.nodes || []).some(n => n.id === e[0]) || !(s.nodes || []).some(n => n.id === e[1])) bad.push(w + ': edge to a missing node');
        };
        if (d.schemeToday) check(d.schemeToday, 'today');
        for (const o of schemes) check(o.scheme, 'option ' + o.id);
        if (bad.length) fail(w + 'the scheme does not meet the standard:\n- ' + bad.join('\n- '));
        if (!fs.existsSync(path.join(dir, 'kit', 'scheme.js'))) fail('This board has no kit/scheme.js: use a mock (HTML) per option instead of a scheme');
        const attr = s => String(s).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;');
        const sec = (v, label, spec) => `<section data-v="${v}" data-label="${attr(label)}"><script type="application/json" data-scheme>${JSON.stringify({ title: v === 'today' ? 'Today' : label, ...spec }).replace(/<\//g, '<\\/')}</script></section>`;
        const parts = [];
        if (d.schemeToday) parts.push(sec('today', 'Today', d.schemeToday));
        opts.forEach((o, i) => { if (o.scheme) { const label = String.fromCharCode(65 + i) + ' · ' + (o.label || o.id); parts.push(sec(o.id, label, o.scheme)); o.proto = `protos/${d.id}.html?v=${o.id}`; delete o.mock } });
        const tokens = fs.existsSync(path.join(dir, 'kit', 'tokens.css')) ? '<link rel="stylesheet" href="../kit/tokens.css">' : '';
        fs.mkdirSync(path.join(dir, 'protos'), { recursive: true });
        fs.writeFileSync(path.join(dir, 'protos', d.id + '.html'), `<!doctype html><html><head><meta charset="utf-8"><title>${attr(d.title)}</title>${tokens}
    <!-- Generated by Steerify from the choice's scheme specs (scheme standard): edit the choice, not this file. -->
    </head><body data-w="1200" data-h="750" style="margin:0">
    ${parts.join('\n')}
    <script src="../kit/scheme.js"></script><script src="../kit/proto.js"></script></body></html>`);
      }
    }


    if (cmd === 'chapter') {
      const items = (a.items || []).map(x => typeof x === 'string' ? (x ? [x, 'todo'] : null)
        : (x && x.text ? (KINDS.includes(x.kind) ? [x.text, 'todo', { kind: x.kind }] : [x.text, 'todo']) : null)).filter(Boolean);
      if (!a.name || !items.length) fail('name and items are required');
      b.tracks = b.tracks || [];
      if (b.tracks.some(t => t.name === a.name && !t.draft)) fail('Chapter already on the roadmap: ' + a.name);
      b.tracks = b.tracks.filter(t => t.name !== a.name);
      const t = { name: a.name, area: a.area || undefined, draft: true, items };
      if (a.objective) t.objective = a.objective; if (a.request) t.request = String(a.request).replace(/^request:/, '');
      b.tracks.push(t);
      const reqs = a.requirements || [];
      if (reqs.length) {
        b.requirements = (b.requirements || []).filter(g => g.h !== a.name);
        b.requirements.push({ area: a.area || undefined, h: a.name, draft: true, request: t.request,
          items: reqs.map(r => ({ id: r.id, text: r.text, status: 'proposed', src: 'Claude (cloud), ' + day })) });
      }
      out = `draft chapter ${a.name} (${items.length} key results, ${reqs.length} requirements): the user approves it in Steerify`;
    } else if (cmd === 'choice') {
      const d = a; prepare(d, 'A choice: ');
      d.added = d.added || day;
      if (d.from) d.from = String(d.from);
      b.decisions = b.decisions || [];
      const i = b.decisions.findIndex(x => x.id === d.id);
      if (i >= 0) { if (b.decisions[i].from && !d.from) d.from = b.decisions[i].from; d.revisedAt = new Date().toISOString(); b.decisions[i] = d } else b.decisions.push(d);
      out = (i >= 0 ? 'revised ' : 'added ') + d.id + ': the user answers it in Steerify';
    } else if (cmd === 'deck') {
      const pages = a.pages || [];
      if (!a.id || !a.title) fail('a deck needs id, title and pages');
      if (pages.length < 2 || pages.length > 12) fail('a deck has 2–12 pages (has ' + pages.length + '); a single question is a choice');
      b.decks = b.decks || []; b.decisions = b.decisions || [];
      const errs = [], ids = new Set(), topics = [];
      pages.forEach((p, i) => {
        const w = 'page ' + (i + 1);
        p.id = p.id || a.id + '-' + (i + 1); p.topic = String(p.topic || '').trim();
        if (!p.topic) errs.push(w + ': needs a topic (the group it is counted in)');
        else if (p.topic.length > 24) errs.push(w + ': topic too long (' + p.topic.length + ' > 24)');
        else if (topics[topics.length - 1] !== p.topic) { if (topics.includes(p.topic)) errs.push(w + ': topic "' + p.topic + '" comes back after another topic: keep a topic\'s pages together'); topics.push(p.topic) }
        if (ids.has(p.id)) errs.push(w + ': page id ' + p.id + ' twice'); ids.add(p.id);
        const e = b.decisions.find(x => x.id === p.id); if (e && e.deck !== a.id) errs.push(w + ': id ' + p.id + ' is already a choice on the board');
        if (p.simple) errs.push(w + ': no simple pages in a deck (a yes/no question is its own choice)');
        for (const o of p.options || []) if (!o.proto && !o.scheme && !o.shot) errs.push(w + ', option ' + (o.id || '?') + ': no visual. Give it a scheme (logic scheme), a proto (UI mockup) or a shot (picture)');
      });
      if (errs.length) fail('Deck not added:\n- ' + errs.join('\n- '));
      pages.forEach((p, i) => { delete p.simple; p.deck = a.id; prepare(p, 'Deck not added, page ' + (i + 1) + ' (' + p.id + '): ') });
      const now = new Date().toISOString();
      const at = b.decks.findIndex(x => x.id === a.id), old = at >= 0 ? b.decks[at] : null;
      const deck = { id: a.id, title: a.title };
      if (a.why) deck.why = a.why;
      const from = (old && old.from) || (a.from ? String(a.from) : ''); if (from) deck.from = from;
      deck.added = (old && old.added) || day; if (old) deck.revisedAt = now;
      deck.topics = [];
      for (const p of pages) { const t = deck.topics[deck.topics.length - 1]; if (t && t.name === p.topic) t.pages.push(p.id); else deck.topics.push({ name: p.topic, pages: [p.id] }) }
      const canon = v => JSON.stringify(v, (k, x) => x && typeof x === 'object' && !Array.isArray(x) ? Object.fromEntries(Object.keys(x).sort().map(n => [n, x[n]])) : x);
      b.decisions = b.decisions.filter(x => x.deck !== a.id || ids.has(x.id));   // pages a revision dropped
      for (const p of pages) {
        if (from) p.from = from;
        const i = b.decisions.findIndex(x => x.id === p.id);
        if (i >= 0) {
          const same = canon({ ...b.decisions[i], added: 0, revisedAt: 0, from: 0 }) === canon({ ...p, added: 0, revisedAt: 0, from: 0 });
          p.added = b.decisions[i].added || day;
          if (same) { if (b.decisions[i].revisedAt) p.revisedAt = b.decisions[i].revisedAt } else p.revisedAt = now;   // an unchanged page keeps its pick
          b.decisions[i] = p;
        } else { p.added = day; b.decisions.push(p) }
      }
      if (old) b.decks[at] = deck; else b.decks.push(deck);
      out = (old ? 'revised deck ' : 'added deck ') + a.id + ': ' + pages.length + ' pages in ' + deck.topics.length + ' topics: the user picks inside it in Steerify, then sends the whole set';
    } else fail('unknown command ' + cmd + ' (chapter | choice | deck)');

    fs.writeFileSync(P, JSON.stringify(b, null, indent) + '\n');
    console.log(out);
    """#
}
