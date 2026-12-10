#!/usr/bin/env node
// The core loop in numbers (chapter "The core loop", the weekly review task): how choices and tests go, and what the
// stop check caught, for a window of days, compared with the window before.
//   node scripts/core-loop-stats.mjs <board dir> [days=7] [--before=<ISO day>]   → JSON on stdout
// Reads only: board.json, decisions.json, delivered.json, mockups/, ~/Library/Application Support/Steerify/process-checks.jsonl
import { readFileSync, existsSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { homedir } from 'node:os';

const args = process.argv.slice(2);
const dir = args.find((a) => !a.startsWith('--') && !/^\d+$/.test(a)) || '.steerify';
const days = +(args.find((a) => /^\d+$/.test(a)) || 7);
const split = (args.find((a) => a.startsWith('--before=')) || '').slice(9);
const j = (f, d) => { try { return JSON.parse(readFileSync(join(dir, f), 'utf8')); } catch { return d; } };
const board = j('board.json', {}), dec = j('decisions.json', {}).choices || {}, items = j('delivered.json', {}).items || [];
const DAY = 86400e3, now = Date.now();
// Window = the last `days` days; with --before=<day>: [day - days, day) vs [day, day + days).
const end = split ? Date.parse(split) + days * DAY : now, start = end - days * DAY, prevStart = start - days * DAY;
const inW = (t, a, b) => { const x = Date.parse(t || ''); return x >= a && x < b; };

function choices(a, b) {
  const ds = (board.decisions || []).filter((d) => inW(d.added, a, b) || inW((dec[d.id] || {}).at, a, b));
  const answered = ds.filter((d) => (dec[d.id] || {}).pick);
  const hours = answered.map((d) => (Date.parse(dec[d.id].at) - Date.parse(d.added)) / 3600e3).filter((h) => h >= 0).sort((x, y) => x - y);
  const med = hours.length ? hours[Math.floor(hours.length / 2)] : null;
  const withNote = answered.filter((d) => (dec[d.id].note || '').trim()).length;
  const more = answered.filter((d) => dec[d.id].pick === '__more').length;
  const revised = ds.filter((d) => d.revisedAt).length;
  const visual = ds.filter((d) => !d.simple && (d.options || []).some((o) => o.proto || o.shot)).length;
  const pros = ds.filter((d) => (d.options || []).every((o) => (o.points || []).some((p) => p.startsWith('✓')) && (o.points || []).some((p) => p.startsWith('✕')))).length;
  return { asked: ds.length, answered: answered.length, medianHoursToPick: med === null ? null : +med.toFixed(1), withNote, moreOptions: more, revised, liveOrPictures: visual, withProsAndCons: pros };
}

function tests(a, b) {
  const its = items.filter((x) => inW(x.added, a, b));
  const v = (x) => dec['ship:' + x.id] || {};
  const picks = its.map((x) => v(x).pick).filter(Boolean);
  const noPic = its.filter((x) => (x.tests || []).some((t) => !t.img && !t.result)).length;
  const withProd = its.filter((x) => (x.tests || []).some((t) => ['prod', 'production', 'live'].includes(String(t.when || t.stage || '').toLowerCase()))).length;
  const reworked = its.filter((x) => (x.version || 1) > 1).length;
  const why = {};
  for (const x of its.filter((x) => (x.version || 1) > 1)) { const k = x.why || 'unknown'; why[k] = (why[k] || 0) + 1; }
  return { delivered: its.length, ok: picks.filter((p) => p === 'ok').length, refine: picks.filter((p) => p === 'refine').length, broken: picks.filter((p) => p === 'broken').length,
    testsWithoutPicture: noPic, withProdTest: withProd, needed2ndVersion: reworked, whyNewVersion: why };
}

function stops(a, b) {
  const f = join(homedir(), 'Library/Application Support/Steerify/process-checks.jsonl');
  if (!existsSync(f)) return { checked: 0, note: 'no log yet' };
  const rows = readFileSync(f, 'utf8').split('\n').filter(Boolean).map((l) => { try { return JSON.parse(l); } catch { return null; } }).filter((r) => r && inW(r.at, a, b));
  const n = (k, v) => rows.filter((r) => r[k] === v).length;
  return { checked: rows.length, questionsLeftInChat: n('verdict', 'BOARD'), nudged: n('action', 'nudged'), askedAgainAfterNudge: n('action', 'flagged'), chatOnly: n('verdict', 'CHAT') };
}

function mockups(a, b) {
  const root = join(dir, 'mockups');
  if (!existsSync(root)) return { made: 0 };
  let made = 0, versions = 0;
  for (const m of readdirSync(root)) {
    const mj = (() => { try { return JSON.parse(readFileSync(join(root, m, 'mockup.json'), 'utf8')); } catch { return null; } })();
    for (const v of mj?.versions || []) if (inW(v.at, a, b)) { versions++; if (v.v === 1) made++; }
  }
  return { made, newVersions: versions };
}

const day = (t) => new Date(t).toISOString().slice(0, 10);
const out = {
  window: { from: day(start), to: day(end), days },
  now: { choices: choices(start, end), tests: tests(start, end), stops: stops(start, end), mockups: mockups(start, end) },
  before: { from: day(prevStart), to: day(start), choices: choices(prevStart, start), tests: tests(prevStart, start), stops: stops(prevStart, start), mockups: mockups(prevStart, start) },
};
console.log(JSON.stringify(out, null, 2));
