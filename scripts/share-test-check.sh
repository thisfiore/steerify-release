#!/bin/zsh
# Shared test (request r261210-112222): share a To test card on a local relay, a teammate answers on its page,
# the Mac fetches the marks, "Use their answer" turns them into the verdict, and a re-delivery keeps the link.
# A throwaway board and a local relay; your projects, settings and the real relay are untouched.
#   scripts/share-test-check.sh            build, then test
#   scripts/share-test-check.sh --no-build
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
ROOT=$PWD; T=$(mktemp -d); SUITE=com.frenkfiore.steerify.sharetest.$$; PORT=18771
trap 'kill $RELAY 2>/dev/null; rm -rf $T; defaults delete $SUITE >/dev/null 2>&1' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == "$3" || "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }

B=$T/p/.steerify; mkdir -p $B/img
echo '{"steerify":1,"id":"sharetest","name":"Share test","repos":[],"environments":[{"name":"stage","url":"https://stage.example.com"}]}' > $B/steerify.json
echo '{"decisions":[],"tracks":[]}' > $B/board.json
echo '{"choices":{},"history":[]}' > $B/decisions.json
cp $(ls $ROOT/.steerify/img/**/*.png | head -1) $B/img/t1.png
item() { echo "{\"items\":[{\"id\":\"due\",\"title\":\"Due dates on tasks\",\"area\":\"mac\",\"status\":\"live\",\"kind\":\"stage\",\"version\":$1,\"updated\":\"2026-12-10T10:0$1:00.000Z\",\"what\":\"- Due date under the task\",
 \"tests\":[{\"label\":\"Local check\",\"url\":\"http://localhost:3000/tasks\",\"check\":\"Runs on your Mac\"},
            {\"label\":\"Add a due date\",\"url\":\"https://stage.example.com/tasks/42\",\"check\":\"Date under the task\",\"img\":\"img/t1.png\"},
            {\"label\":\"Sort by due date\",\"url\":\"https://stage.example.com/tasks?sort=due\",\"check\":\"Late first\"}]}]}"; }
item 1 > $B/delivered.json
echo "[\"$B\"]" > $T/ws.json

(cd relay && PUBLIC_URL=http://127.0.0.1:$PORT REVIEW_FILE=$T/rv.json PORT=$PORT node server.mjs >$T/relay.log 2>&1) & RELAY=$!
for i in {1..30}; do curl -s 127.0.0.1:$PORT >/dev/null && break; sleep 0.2; done
app() { STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE STEERIFY_RELAY_URL=http://127.0.0.1:$PORT perl -e 'alarm 60; exec @ARGV' "$BIN" --background --project sharetest --share-test due "$@" 2>&1 | grep '^\[share-test\]'; }

echo "1 · share: only the stage tests, link copied to reviews.json"
OUT=$(app --share-review-secs 0)
ok "tests 2 and 3 are shareable" "$(echo $OUT | grep shareable)" "*shareable \[2, 3\]"
URL=$(echo $OUT | sed -n 's/.*link \(http[^ ]*\).*/\1/p' | head -1)
ok "a link on the relay"        "$URL" "http://127.0.0.1:$PORT/r/*"
ok "stored under test:due"      "$(node -e 'const r=require(process.argv[1]);console.log(Object.keys(r).join(",")+" v"+r["test:due"].version)' $B/reviews.json)" "test:due v1"
PAGE=$(curl -s $URL)
ok "page: 2 tests, not the local one" "$(echo $PAGE | grep -c 'class="t" data-n')/$(echo $PAGE | grep -c 'Local check')" "2/0"
ok "page: test picture"         "$(curl -s -o /dev/null -w '%{http_code}' "$URL/img/0?v=1")" "200"

echo "2 · a teammate answers; Use their answer"
P=${URL#*/r/}
curl -s -XPOST -H 'content-type: application/json' -d '{"name":"Giulia","marks":{"1":{"ok":true},"2":{"ok":false,"note":"Undated first"}},"note":"Fast on stage"}' http://127.0.0.1:$PORT/r/$P/answer >/dev/null
OUT=$(app --share-review-secs 0 --use-first)
ok "Mac fetched her marks"      "$(echo $OUT | grep 'answers 1')" "*Giulia v1 1=ok,2=no*"
ok "verdict: refine + notes"    "$(echo $OUT | grep verdict)" "*verdict refine note Giulia: Fast on stage tests \[\"2=ok\", \"3=Giulia: Undated first\"\]*"
ok "same link (PUT, not a new share)" "$(node -e 'console.log(Object.keys(require(process.argv[1]).reviews).length)' $T/rv.json)" "1"
G=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_item","arguments":{"ref":"test:due"}}}' | STEERIFY_BOARD=$B "$BIN" --mcp 2>/dev/null)
ok "Claude's brief lists teammates" "$(echo $G | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(JSON.parse(s).result.content[0].text);const t=o.teammates[0];console.log(t.name+" "+t.tests.map(x=>x.test+":"+x.ok).join(","))})')" "Giulia 2:true,3:false"

echo "3 · re-delivered: same link, her answer marked as v1"
item 2 > $B/delivered.json
OUT=$(app --share-review-secs 0)
ok "same link"                  "$(echo $OUT | sed -n 's/.*link \(http[^ ]*\).*/\1/p' | head -1)" "$URL"
ok "link now on v2"             "$(node -e 'console.log(require(process.argv[1])["test:due"].version)' $B/reviews.json)" "2"
ok "page says earlier version"  "$(curl -s -H "cookie: $(node -e 'const r=require(process.argv[1]).reviews;const x=Object.values(r)[0];console.log("rv_"+x._id+"="+x.answers[0].id)' $T/rv.json)" $URL | grep -c 'earlier version')" "1"

echo "4 · it fails: the message says why (request r261210-154711)"
mkdir -p $T/old && git archive 80336613^ relay | tar -x -C $T/old && ln -s $ROOT/relay/node_modules $T/old/relay/node_modules
(cd $T/old/relay && PUBLIC_URL=http://127.0.0.1:$((PORT+1)) REVIEW_FILE=$T/rv-old.json PORT=$((PORT+1)) node server.mjs >$T/relay-old.log 2>&1) & OLD=$!
for i in {1..30}; do curl -s 127.0.0.1:$((PORT+1)) >/dev/null && break; sleep 0.2; done
old() { STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE STEERIFY_RELAY_URL=$1 perl -e 'alarm 60; exec @ARGV' "$BIN" --background --project sharetest --share-test due --share-review-secs 0 2>&1 | grep '^\[share-test\] failed'; }
ok "relay from before shared tests" "$(old http://127.0.0.1:$((PORT+1)))" "*failed: the relay is out of date ?it does not know this kind of link yet?"
kill $OLD 2>/dev/null
ok "no relay at all"                "$(old http://127.0.0.1:$((PORT+2)))" "*failed: the relay did not answer*"
ok "the link stays as it was"       "$(node -e 'console.log(require(process.argv[1])["test:due"].url)' $B/reviews.json)" "$URL"

echo "$PASS passed, $FAIL failed"
[ $FAIL = 0 ]
