# The design system format

One folder in the project's repo, next to the code: `design/`. It is the single source; the board kit is made from it.

```
design/
  design.json      the values + every component with a small HTML demo
  components.css   the components as classes (tokens only)
  DESIGN.md        the rules, bullets only (what a session must follow)
  img/             reference screens (full size)
```

## design.json

| Key | What | Example |
| --- | --- | --- |
| `name`, `version`, `about` | the system's name, a number bumped on breaking change, one line | `"Steerify Pixel"` |
| `source` | where the values come from in the code (files, symbols) | `["src/theme.ts → colors"]` |
| `colors` | `{name: {value, use, code?}}`; `name` becomes `--name` in the kit | `"amber": {"value": "#ffb020", "use": "Primary action"}` |
| `aliases` | `{name: otherColor}` → `--name: var(--other)` | `"tab-test": "blue"` |
| `radii` | `{name: {value(px), use}}` → `--r-name` | `"card": {"value": 9}` |
| `fonts` | `{name: {value (CSS stack), use, file?}}` → `--name` | `"pixel": {"value": "\"Silkscreen\",monospace"}` |
| `spacing` | the allowed steps in px → `--s-N` | `[4, 8, 12, 16, 24]` |
| `icons` | `{size, colors: {name: colour}, maps: {name: ["#..#", …]}}` pixel icons as grids (optional) | |
| `components` | `[{name, group, demo, use, file?, kit?, status?}]`: `demo` = a small HTML sample using the kit classes, `group` = its gallery screen (Buttons, Tags, Surfaces…), `use` ≤ 6 words, `file` = the real component, `status: "new"` = proposed, not in the code yet | `{"name": "Primary", "group": "Buttons", "demo": "<span class=\"btn primary\">Save</span>"}` |
| `patterns` | UX patterns: `[{name, group, rule, flow: [{t, c}], do, dont, file?, status?}]`: `flow` = the logic scheme (3 steps, `c` = amber / green / blue), `do` / `dont` = tiny HTML screens (kit classes), `rule` ≤ 6 words (on hover) | `{"name": "Empty → one next step", "flow": [{"t": "Empty"}, {"t": "1 next step", "c": "amber"}]}` |
| `css` | the components stylesheet, relative to the repo | `"design/components.css"` |
| `pictures` | `[{img, caption}]` reference screens (repo paths) | |

**Visual first, little text:** names are 1–3 words, `use` ≤ 6 words. What a component is shows in its demo.

Every value is from the code. `use` is one short line (it is what a session reads to pick the right token).

## DESIGN.md

Short sections, bullets only: **Shape** (radii, layout), **Colour** (one meaning per colour), **Type**, the project's
own style (e.g. **Pixel art**), **Do / don't**. Under 60 lines: a session reads it before every UI change.

## The kit and the gallery

`node ~/.claude/skills/steerify/standards/design-system/kit-from-design.mjs design/design.json <board>/kit` writes
`kit/tokens.css` (+ `@font-face` for font files), `kit/components.css`, `kit/fonts/`, `kit/design-img/` and
**`kit/gallery.html`**: the design system as pictures, one screen per section (Colours · Type · Shape · Icons · one per
component group, 8 tiles max · UX patterns, 6 per screen, scheme + do / don't · Screens). Each tile = the thing itself + its name; `use` shows on hover. NEW ones are
outlined in amber. `--check` exits 1 when the kit is out of date; it refuses to drop a token the old kit used.
Hosted in Steerify with `add_mockup` (`id: design-system`, a screen per section `kit/gallery.html?v=<section>`).

## Adding components and patterns

A design needs a piece the system lacks → add it to `components.css` + `design.json` with `"status": "new"`
(a set of related ones = a new `group`), regenerate, use it in the prototype. The user approves it with the design;
when it is built in the code, set `file` and drop `status`. A new behaviour = a new pattern, the same way.

## steerify.json

`"design": {"system": "design/design.json", "rules": "design/DESIGN.md", "from": "<library id, if started from one>"}`

## Library

`standards/design-system/library/<id>/` holds a ready-made system in the same format (+ `README.md`: what it looks
like, who it suits). Installing one copies it to `design/` and then maps it onto the project's code.
