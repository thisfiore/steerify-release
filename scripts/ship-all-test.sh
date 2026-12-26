#!/bin/zsh
# Request r261224-132518: "Ship all" on the Ready to release row of the sessions, "Shipping…" while a release has them.
# Throwaway boards, invisible copies, dry sessions: nothing is shipped.
#   scripts/ship-all-test.sh [--no-build] [folder for the pictures]
cd "$(dirname "$0")/.."
if [ "$1" = --no-build ]; then shift; else swift build >/dev/null || exit 1; fi
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
T=$(mktemp -d); OUT=${1:-$T}; SUITE=com.frenkfiore.steerify.shipall.$$; mkdir -p "$OUT"
CASES=(ready session run two loose mixed late)
trap 'for n in $CASES; do defaults delete $SUITE.$n >/dev/null 2>&1; done; rm -rf $T' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
item() { echo "{\"id\":\"$1\",\"title\":\"$2\",\"area\":\"$3\",\"status\":\"local\",\"version\":1,\"kind\":\"local\",\"what\":\"- x\",\"added\":\"2026-12-21T10:00:00.000Z\",\"updated\":\"2026-12-21T10:00:00.000Z\",\"tests\":[{\"label\":\"One\",\"check\":\"c\"}]}"; }
# $1 = case, $2 = the To test ids with a session, $3 = ready | session | run
app() {
  local B=$T/$1/.steerify V=; mkdir -p $B $T/$1/app; git init -q $T/$1/app
  echo '{"steerify":1,"id":"sa","name":"Ship all test","repos":[{"name":"app","path":"../app"}],"products":[{"id":"mac","name":"Mac app","areas":["mac"]},{"id":"web","name":"Website","areas":["site"]}]}' > $B/steerify.json
  echo '{"decisions":[],"tracks":[]}' > $B/board.json
  local list=() id
  for id in ${(s:,:)2}; do
    case $id in m1) list+="$(item m1 'Top Bar Alignment' mac)";; m2) list+="$(item m2 'Menu + Previews' mac)";; m3) list+="$(item m3 'Jump Recap Close' mac)";;
      w1) list+="$(item w1 'Pricing Page' site)";; x1) list+="$(item x1 'Loose Script' other)";; esac
    V+="${V:+,}\"ship:$id\":{\"v\":1,\"pick\":\"ok\",\"at\":\"2026-12-22T10:00:00.000Z\"}"
  done
  echo "{\"items\":[${(j:,:)list}]}" > $B/delivered.json; echo "{\"choices\":{$V},\"history\":[]}" > $B/decisions.json
  echo "[\"$B\"]" > $T/$1.json
  # "first-run done" as in the other tests: the pixel guide stays out of the picture.
  STEERIFY_WORKSPACES=$T/$1.json STEERIFY_PREFS_SUITE=$SUITE.$1 perl -e 'alarm 40; exec @ARGV' "$BIN" --background --dry-sessions --project sa \
    --ship-all-demo $2 $3 ${4:-look} --snapshot "$OUT/$1.png" 7 > $T/$1.out 2>&1
}
row() { sed -n 's/^\[shipall\] row=[0-9]* buttons=//p' $T/$1.out; }
press() { sed -n 's/^\[shipall\] press //p' $T/$1.out; }
P=(); app ready m1,m2,m3 ready & P+=($!); app session m1,m2,m3 session press & P+=($!); app run m1,m2,m3 run press & P+=($!); app two m1,m2,w1 ready press & P+=($!)
wait $P; P=()
app loose x1 ready press & P+=($!); app mixed m1,w1 session & P+=($!); app late m1,m2 ready press & P+=($!)
wait $P
ok "3 ready: one button"             "$(row ready)"   "Ship all · 3"
ok "it opens the ship sheet"         "$(press late)"  "Ship all · 2: sheet=mac run=- session=- focus=-"
ok "a release session has them"      "$(row session)" "Shipping Mac app…"
ok "it opens that session"           "$(press session)" "Shipping Mac app…: sheet=- run=- session=release:sa focus=-"
ok "a product run has them"          "$(row run)"     "Shipping Mac app…"
ok "it opens the shipping window"    "$(press run)"   "Shipping Mac app…: sheet=- run=sa/mac session=- focus=-"
ok "two products: one button each"   "$(row two)"     "Ship Mac app · 2 | Ship Website · 1"
ok "each opens its own sheet"        "$(press two | tr '\n' '|')" "Ship Mac app · 2: sheet=mac run=- session=- focus=-|Ship Website · 1: sheet=web run=- session=- focus=-|"
ok "no product owns it: Release tab" "$(press loose)" "Ship all · 1: sheet=- run=- session=- focus=release:x1"
ok "one ships, the other waits"      "$(row mixed)"   "Shipping Mac app… | Ship Website · 1"
echo "$PASS ok, $FAIL failed"; [ $FAIL = 0 ]
