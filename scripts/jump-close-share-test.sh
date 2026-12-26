#!/bin/zsh
# Request r261224-124414: ⌘J walks choices and tests only; an OK closes the full-screen test from any picture;
# a deck's decisions are shared with their pictures. Throwaway boards, a local relay; the app copies run at the same time.
#   scripts/jump-close-share-test.sh [--no-build]
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
ROOT=$PWD; T=$(mktemp -d); SUITE=com.frenkfiore.steerify.jumptest.$$; PORT=18791
trap 'kill $RELAY 2>/dev/null; for n in jump k1 k2 k3 k4 k5 share; do defaults delete $SUITE.$n >/dev/null 2>&1; done; rm -rf $T' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == "$3" || "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
# A board: a deck (page 1 picked), an old open choice, a parked one, a picked one nobody builds (START), a draft chapter,
# a new test, a test sent back (START), and t1: 3 pictures. $1 = name, $2 = decisions, $3 = t1's status, $4 = more tests of t1.
board() {
  local B=$T/$1/.steerify; mkdir -p $B/img
  for n in 1 2 3; do cp $ROOT/.steerify/img/test/deck-enter-review.png $B/img/t$n.png; done
  echo '{"steerify":1,"id":"jt","name":"Jump test","repos":[]}' > $B/steerify.json
  local O='[{"id":"A","label":"Option A","rec":true,"points":["✓ fast"],"shot":"img/t1.png"},{"id":"B","label":"Option B","points":["✕ slow"],"shot":"img/t2.png"}]'
  echo "{\"decisions\":[{\"id\":\"old\",\"title\":\"Old choice\",\"added\":\"2026-09-01\",\"options\":$O},{\"id\":\"parked\",\"title\":\"Parked\",\"options\":$O},{\"id\":\"picked\",\"title\":\"Picked\",\"options\":$O},
   {\"id\":\"d-1\",\"deck\":\"d\",\"topic\":\"Look\",\"title\":\"How it looks\",\"options\":$O},{\"id\":\"d-2\",\"deck\":\"d\",\"topic\":\"Look\",\"title\":\"Where it is\",\"options\":$O}],
   \"decks\":[{\"id\":\"d\",\"title\":\"A deck\",\"topics\":[{\"name\":\"Look\",\"pages\":[\"d-1\",\"d-2\"]}]}],
   \"tracks\":[{\"name\":\"Draft one\",\"draft\":true,\"items\":[{\"text\":\"x\",\"status\":\"you\"}]}]}" > $B/board.json
  local X='"version":1,"kind":"local","what":"- x","added":"2026-12-21T10:00:00.000Z","updated":"2026-12-21T10:00:00.000Z"'
  echo "{\"items\":[{\"id\":\"t1\",\"title\":\"Three pictures\",\"status\":\"${3:-local}\",$X,\"tests\":[{\"label\":\"One\",\"check\":\"c\",\"img\":\"img/t1.png\"},
   {\"label\":\"Two\",\"check\":\"c\",\"img\":\"img/t2.png\"},{\"label\":\"Three\",\"check\":\"c\",\"img\":\"img/t3.png\"}$4]},
   {\"id\":\"back\",\"title\":\"Sent back\",\"status\":\"local\",$X,\"tests\":[{\"label\":\"One\",\"check\":\"c\"}]}]}" > $B/delivered.json
  echo "{\"choices\":{\"ship:back\":{\"v\":1,\"pick\":\"refine\",\"at\":\"2026-12-22T10:00:00.000Z\"},\"parked\":{\"parked\":true},\"picked\":{\"pick\":\"A\",\"at\":\"2026-12-22T10:00:00.000Z\"},
   \"d-1\":{\"pick\":\"B\",\"mix\":[\"A\"],\"note\":\"Bigger title\",\"at\":\"2026-12-22T10:00:00.000Z\"}${2:+,$2}},\"history\":[]}" > $B/decisions.json
  echo "[\"$B\"]" > $T/$1.json
}
app() { local n=$1; shift; STEERIFY_WORKSPACES=$T/$n.json STEERIFY_PREFS_SUITE=$SUITE.$n STEERIFY_RELAY_URL=http://127.0.0.1:$PORT perl -e 'alarm 45; exec @ARGV' "$BIN" --background --project jt "$@" > $T/$n.out 2>&1; }
# $1 = name, $2 = keys, $3 = the picture it opens on.
keys() { app $1 --tab test --preview test:t1 --preview-index $3 --keys "$2" 3.5 --jump-list 9 --snapshot $T/$1.png 20; }
said() { echo "$(sed -n 's/^open: //p' $T/$1.out) · $(node -e 'const c=require(process.argv[1]).choices["ship:t1"]||{};console.log(Object.keys(c.tests||{}).filter(k=>c.tests[k].ok).length+" ok · "+(c.pick||"none"))' $T/$1/.steerify/decisions.json)"; }
T3='"tests":{"0":{"ok":true},"2":{"ok":true}}'
PROD=',{"label":"Live","when":"prod","url":"https://example.com/x","check":"c","img":"img/t3.png"}'
board jump
board k1 "\"ship:t1\":{\"v\":1,$T3}"                                  # test 2 of 3 is the last one open
board k2 "\"ship:t1\":{\"v\":1,$T3}"
board k3 "\"ship:t1\":{\"v\":1,\"tests\":{\"0\":{\"ok\":true},\"1\":{\"ok\":true},\"2\":{\"ok\":true}},\"pick\":\"ok\"}" live "$PROD"
board k4 "" live "$PROD"
board k5 "\"ship:t1\":{\"v\":1,\"tests\":{\"0\":{\"ok\":true},\"1\":{\"refine\":true}}}"
board share
(cd relay && PUBLIC_URL=http://127.0.0.1:$PORT REVIEW_FILE=$T/rv.json PORT=$PORT exec node server.mjs >$T/relay.log 2>&1) & RELAY=$!
P=(); app jump --jump-list 5 & P+=($!)
keys k1 "a" 1 & P+=($!); keys k2 "a_=" 1 & P+=($!); keys k3 "a" 1 & P+=($!)
wait $P; P=()
keys k4 "aaaa=" 0 & P+=($!); keys k5 "a=" 2 & P+=($!); app share --share-deck d & P+=($!)
wait $P

echo "1 · ⌘J: every choice and test, nothing to start"
J=" $(sed -n 's/^jump: //p' $T/jump.out) "
ok "the test, the deck once, the old choice" "$J" " test:t1=TEST deck:d=DECK choice:old=CHOICE "
echo "2 · full screen: approved = closed"
ok "last open test OK'd on picture 2: ↩ is still yours to press" "$(said k1)" "test:t1 · 3 ok · none"
ok "then ↩ from there: OK, closed"          "$(said k2)" "none · 3 ok · ok"
ok "OK'd before, live: the prod test closes it" "$(said k3)" "none · 4 ok · ok"
ok "never OK'd, live: A A A A ↩ closes it"  "$(said k4)" "none · 4 ok · ok"
ok "one test sent back: ↩ = Refine, stays"  "$(said k5)" "test:t1 · 2 ok · refine"
echo "3 · the deck's decisions on a link"
URL=$(sed -n 's/.*link \(http[^ ]*\).*/\1/p' $T/share.out)
ok "a link"                                 "$URL" "http://127.0.0.1:$PORT/r/*"
H=$(curl -s $URL)
ok "pick, blend, note, what is open"        "$(for x in 'Option B' '+ Option A' 'Bigger title' 'Still open' '1 of 2 decided'; do [[ $H == *$x* ]] && echo -n y || echo -n n; done)" "yyyyy"
ok "its two pictures"                       "$(curl -s -o /dev/null -w '%{http_code} %{content_type}' "$URL/img/0?v=1") $(curl -s -o /dev/null -w '%{http_code}' "$URL/img/1?v=1")" "200 image/jpeg 200"
curl -s -XPOST -H 'content-type: application/json' -d '{"name":"Giulia","note":"Title on two lines?"}' ${URL}/answer >/dev/null
app share --share-deck d
ok "her comment is on the Mac"              "$(cat $T/share.out)" "*comments 1: Giulia “Title on two lines?”*"
ok "same link after an update"              "$(sed -n 's/.*link \(http[^ ]*\).*/\1/p' $T/share.out)" "$URL"
ok "Claude reads it with the deck"          "$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_item","arguments":{"ref":"deck:d"}}}' | STEERIFY_BOARD=$T/share/.steerify "$BIN" --mcp 2>/dev/null)" "*Title on two lines?*"
echo; echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
