# Install the Design system standard

Goal: the project's look is written once in the repo (`design/`, format in `FORMAT.md` next to this file), the
board's kit is made from it, and every Claude session that touches UI follows it.

Work in this order. Check what is already there first; never do a step twice.

## 1. Find
Read the code's real design: CSS variables, Tailwind config, theme files, a Swift / Kotlin palette, fonts folder,
the main components (shell, nav, card, button, pill, table, field, modal, toast). Also read the board's `kit/` if it
exists (its tokens are a good map) and any brand files.
**No design in the code yet** (new project, or the user wants a new look) → offer the library with a choice: each
system in `library/` as an option with its `preview.png` (or a kit prototype in it), plus "Use what is in the code".

## 2. Write design/
`design/design.json`, `design/components.css`, `design/DESIGN.md` in the repo, per `FORMAT.md`. Only real values;
`source` names the files. Every component gets a `demo` (visual first: little text, names 1–3 words).
Keep the names the board kit already uses (`--bg`, `--amber`, …) so existing prototypes keep working.
Values that disagree in the code (two greys for the same thing) → ask with a choice, don't pick silently.
2–4 reference pictures of key screens into `design/img/` (full size), if the app runs.
Started from a library system: copy its files, then map each token to the project's code (or write the code side:
CSS variables / palette file) and set `"from"` in steerify.json.

## 3. Kit + gallery
`node <this folder>/kit-from-design.mjs design/design.json $STEERIFY_BOARD/kit` (tokens, components, fonts, gallery).
No `data.js` / `catalog.html` / `proto.js` yet → add them as `~/.claude/skills/steerify/kit/README.md` says.
Open `kit/gallery.html` next to the real app; fix `design/` (never the kit) until each tile looks like the app.
Then host it: `add_mockup` `{id: "design-system", title: "<name> design system", chapter, screens: one per gallery
section {proto: "kit/gallery.html?v=<section>", caption}}`.

## 4. Sessions
`steerify.json → design` = `{"system": "design/design.json", "rules": "design/DESIGN.md"}`. If the repo has a
`CLAUDE.md`, add one line: "UI: follow design/DESIGN.md; values in design/design.json (add a token there first)".

## 5. Check
Pick one real screen and list where the code uses a value that is not in design.json (hard-coded colour, radius).
Don't fix them: put the count in the delivery and, if any, `add_roadmap_item` "Drift: N values outside the design system".

## Finish
One To test card, `kind: "design"`: a picture per gallery screen, the drift count. Then
`update_request` (status done, one line).
