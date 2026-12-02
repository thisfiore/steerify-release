# Steerify Pixel: how Steerify looks

Values live in `design.json` (from `enum Brand`). This file is the rules. Every session that touches UI reads both.

## Shape
- Black canvas (`canvas`); the board, sessions and modals sit on it as rounded cards (`radius.canvas` 18).
- Inside a card: inner cards `radius.card` 9, buttons and inputs `radius.btn` 6, pills `radius.pill` 3.
- Headers of scrolling pages stay sticky.

## Colour
- Dark only. Text `ink`, secondary `mute`, headlines `cream`.
- One meaning per colour: amber = act now / choices, blue = To test, green = done / roadmap, violet = your turn /
  requirements, red = broken, claude = Claude and release. Never a colour for decoration only.
- No new colours: a missing one is added to `design.json` first (and to `enum Brand`).

## Type
- Body and titles: system font. Labels in caps: Silkscreen (`Brand.label()`), only 8 / 12 / 16 pt.
- Ids, commands, terminals: mono.

## Pixel art
- Icons for item kinds and tabs are `PixelIcon` (9×9), never SF Symbols.
- Scenes (beach, boat, crab) are drawn on a 4 px grid in Canvas; they pause when the window is in the background and
  show a still frame with Reduce Motion.

## Do / don't
- Do: short labels, one idea per line, the item's colour on its icon.
- Don't: gradients, drop shadows on inner cards, more than one amber button per view.
