#!/bin/zsh
# To test full screen, keys only (request r261221-153522): A = Looks right on the test you are on, then the next one;
# ↩ = the verdict your answers point to (OK, OK · ship it, Refine). An invisible window takes the keys.
# A throwaway board in a temp folder; your projects and settings are untouched.
#   scripts/test-keys-test.sh            build, then test
#   scripts/test-keys-test.sh --no-build
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
ROOT=$PWD; T=$(mktemp -d); SUITE=com.frenkfiore.steerify.testkeys.$$
trap 'rm -rf $T; defaults delete $SUITE >/dev/null 2>&1' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
B=$T/p/.steerify
mkdir -p $B/img
for n in 1 2 3; do cp $ROOT/.steerify/img/test/deck-enter-review.png $B/img/t$n.png; done
echo '{"steerify":1,"id":"keystest","name":"Keys test","repos":[]}' > $B/steerify.json
echo '{"decisions":[],"tracks":[]}' > $B/board.json
# 3 tests with a picture and an automated run (no picture); $1 = an optional prod test.
item() {
  echo "{\"items\":[{\"id\":\"t1\",\"title\":\"Three pictures and a run\",\"status\":\"local\",\"version\":1,\"kind\":\"local\",\"what\":\"- x\",\"added\":\"2026-12-21T10:00:00.000Z\",\"tests\":[
   {\"label\":\"One\",\"check\":\"c\",\"img\":\"img/t1.png\"},{\"label\":\"Two\",\"check\":\"c\",\"img\":\"img/t2.png\"},{\"label\":\"Three\",\"check\":\"c\",\"img\":\"img/t3.png\"},
   {\"label\":\"Run\",\"check\":\"c\",\"result\":{\"cmd\":\"x\",\"passed\":3,\"failed\":0}}$1]}]}" > $B/delivered.json
}
# $1 = keys ("a" = A, "=" = ↩), $2 = the per-test answers before. Prints the 4 tests (ok / R / -) · the verdict.
keys() {
  echo "{\"choices\":{\"ship:t1\":{\"v\":1,\"tests\":${2:-\{\}}}},\"history\":[]}" > $B/decisions.json
  STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE perl -e 'alarm 45; exec @ARGV' "$BIN" --background --project keystest --tab test --preview test:t1 --keys "$1" 3.5 --snapshot $T/keys.png 8 >/dev/null 2>&1
  node -e 'const d=require(process.argv[1]+"/decisions.json"),c=d.choices["ship:t1"]||{},t=c.tests||{};
    console.log([0,1,2,3].map(i=>t[i]&&t[i].ok?"ok":t[i]&&t[i].refine?"R":"-").join(" ")+" · "+(c.pick||"none"))' $B
}
echo "[\"$B\"]" > $T/ws.json
item
echo "1 · A walks the tests"
ok "A A A A: every test OK, no verdict yet"  "$(keys aaaa)" "ok ok ok ok · none"
ok "A A: the first two"                       "$(keys aa)" "ok ok - - · none"
ok "A on a test already OK: the next open one" "$(keys a '{"0":{"ok":true}}')" "ok ok - - · none"
echo "2 · ↩ gives the verdict once every test is answered"
ok "A A A A ↩: OK"                            "$(keys aaaa=)" "ok ok ok ok · ok"
ok "↩ with tests open: no verdict"            "$(keys a=)" "ok - - - · none"
ok "a test marked To refine: ↩ = Refine"      "$(keys aaa= '{"1":{"refine":true}}')" "ok R ok ok · refine"
# KEYS_SHOTS=<folder>: keep pictures of the panel after A A A (one test left) and A A A A (↩ next).
if [ -n "$KEYS_SHOTS" ]; then
  keys aaa >/dev/null; cp $T/keys.png $KEYS_SHOTS/keys-one-left.png
  keys aaaa >/dev/null; cp $T/keys.png $KEYS_SHOTS/keys-enter.png
fi
echo; echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
