#!/bin/zsh
# Decision decks: the deck format (ask_deck in Sources/SteerApp/MCP.swift, `deck` in board.mjs, Decks.swift).
# A throwaway board in a temp folder; your projects and settings are untouched.
#   scripts/deck-test.sh            build, then test
#   scripts/deck-test.sh --no-build
# DECK_PART=board (1–6), phone (7), keys (8, the keys on a page) or flow (8, ↩ to the end) runs one part: they are
# independent, run them at the same time.
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
ROOT=$PWD; T=$(mktemp -d); SUITE=com.frenkfiore.steerify.decktest.$$
trap 'rm -rf $T; defaults delete $SUITE >/dev/null 2>&1' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == "$3" || "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
B=$T/p/.steerify
fresh() {
  rm -rf $T/p; mkdir -p $B/protos $B/img; cp -R $ROOT/.steerify/kit $B/kit
  echo '{"steerify":1,"id":"decktest","name":"Deck test","repos":[]}' > $B/steerify.json
  echo '{\n "decisions": [\n  {"id":"old-choice","title":"An old choice","options":[]}\n ],\n "tracks": []\n}' > $B/board.json
  echo '{"choices":{},"history":[]}' > $B/decisions.json
  echo '<section data-v="A"></section><section data-v="B"></section>' > $B/protos/ui.html
  # board.mjs as the app installs it: the script inside BoardScript.swift
  awk '/static let source = #"""/{on=1;next} /^    """#/{on=0} on{sub(/^    /,"");print}' $ROOT/Sources/SteerApp/BoardScript.swift > $B/board.mjs
}
# One MCP tool call on the temp board; prints "ok|ERR <first line of the answer>".
mcp() {
  node -e 'const [n,a]=process.argv.slice(1);console.log(JSON.stringify({jsonrpc:"2.0",id:1,method:"tools/call",params:{name:n,arguments:JSON.parse(a)}}))' "$1" "$2" \
   | STEERIFY_BOARD=$B STEERIFY_ITEM=${ITEM-request:r1} "$BIN" --mcp 2>/dev/null \
   | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const r=JSON.parse(s).result;console.log((r.isError?"ERR ":"ok ")+r.content[0].text)})'
}
q() { node -e 'const b=require(process.argv[1]+"/board.json"),d=require(process.argv[1]+"/decisions.json");console.log(eval(process.argv[2]))' $B "$1"; }
SCH='{"nodes":[{"id":"a","label":"Guest","who":"user"},{"id":"b","label":"Board","who":"board"}],"edges":[["a","b","verdict"]]}'
opt() { echo "{\"id\":\"$1\",\"label\":\"Option $1\"${2:+,\"rec\":true},\"pros\":[\"fast\"],\"cons\":[\"new\"],$3}"; }
ui() { echo "[$(opt A 1 '"proto":"protos/ui.html?v=A"'),$(opt B '' '"proto":"protos/ui.html?v=B"')]"; }
sc() { echo "[$(opt A 1 "\"scheme\":$SCH"),$(opt B '' "\"scheme\":$SCH")]"; }
page() { echo "{\"topic\":\"$1\",\"title\":\"$2\",\"why\":\"w\",\"options\":$3${4:+,$4}}"; }
deck() { echo "{\"deck\":{\"id\":\"team\",\"title\":\"Team boards\",\"pages\":[$1]}}"; }
THREE="$(page Invite 'How to invite' "$(ui)"),$(page Invite 'When it expires' "$(sc)"),$(page Notify 'Who hears it' "$(sc)")"

echo "[\"$B\"]" > $T/ws.json
defaults write $SUITE nudgeBaseline "2000-01-01T00:00:00.000Z"
part() { [[ -z $DECK_PART || $DECK_PART == $1 ]]; }
if part board; then
echo "1 · ask_deck: a deck with 3 pages in 2 topics"
fresh
ok "added"                    "$(mcp ask_deck "$(deck "$THREE")" | head -1)" "ok added deck team: 3 pages in 2 topics (Invite 2, Notify 1)"
ok "one deck on the board"    "$(q 'b.decks.length+" "+b.decks[0].topics.map(t=>t.name+":"+t.pages.join("+")).join(" ")')" "1 Invite:team-1+team-2 Notify:team-3"
ok "pages are choices"        "$(q 'b.decisions.filter(d=>d.deck==="team").map(d=>d.id+"/"+d.topic).join(" ")')" "team-1/Invite team-2/Invite team-3/Notify"
ok "pages carry the origin"   "$(q 'b.decks[0].from+" "+b.decisions[1].from')" "request:r1 request:r1"
ok "pros and cons as points"  "$(q 'b.decisions[1].options[0].points.join("|")')" "✓ fast|✕ new"
ok "scheme page drawn"        "$(q 'b.decisions[2].options[0].proto')$( [ -f $B/protos/team-2.html ] && echo ' file')" "protos/team-2.html?v=A file"
ok "other choices untouched"  "$(q 'b.decisions[0].id')" "old-choice"

echo "2 · ask_deck refuses what is not a deck"
fresh; H=$(md5 -q $B/board.json)
NOPIC="[$(opt A 1 '"proto":"protos/ui.html?v=A"'),$(opt B '' '"mock":"<div>words</div>"')]"
ok "an option without a visual" "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)"),$(page Invite P2 "$NOPIC")")")" "ERR Deck not added:*page 2, option B: no visual*"
ok "a simple page"            "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)"),$(page Invite P2 "$(ui)" '"simple":true')")")" "ERR *no simple pages*"
ok "one page only"            "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)")")")" "ERR a deck has 2–12 pages*"
ok "a page without a topic"   "$(mcp ask_deck "$(deck "$(page '' P1 "$(ui)"),$(page Invite P2 "$(ui)")")")" "ERR *page 1: needs a topic*"
ok "a topic that comes back"  "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)"),$(page Notify P2 "$(ui)"),$(page Invite P3 "$(ui)")")")" "ERR *comes back after another topic*"
ok "no recommended option"    "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)"),$(page Invite P2 "[$(opt A '' '"proto":"protos/ui.html?v=A"'),$(opt B '' '"proto":"protos/ui.html?v=B"')]")")")" "ERR *page 2: exactly one option needs rec: true*"
ok "an option without a con"  "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)"),$(page Invite P2 '[{"id":"A","label":"A","rec":true,"pros":["x"],"proto":"protos/ui.html?v=A"},{"id":"B","label":"B","pros":["x"],"cons":["y"],"proto":"protos/ui.html?v=B"}]')")")" "ERR Deck not added, page 2*Every option needs at least one pro and one con*"
ok "a mockup that is missing" "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)"),$(page Invite P2 "[$(opt A 1 '"proto":"protos/nope.html?v=A"'),$(opt B '' '"proto":"protos/ui.html?v=B"')]")")")" "ERR *protos/nope.html does not exist*"
ok "a page id already taken"  "$(mcp ask_deck "$(deck "$(page Invite P1 "$(ui)" '"id":"old-choice"'),$(page Invite P2 "$(ui)")")")" "ERR *old-choice is already a choice*"
ok "board unchanged"          "$(md5 -q $B/board.json)" "$H"

echo "3 · picks, the summary and reading the deck"
fresh; mcp ask_deck "$(deck "$THREE")" >/dev/null
ok "summary: one deck line"   "$(mcp board_summary '{}' | grep -c 'deck:team — Team boards \[0 of 3 picked · the user is still picking')" "1"
ok "summary: no page listed"  "$(mcp board_summary '{}' | grep -c 'choice:team-')" "0"
echo '{"choices":{"team-1":{"pick":"B","note":"link dies in 7 days","at":"2026-12-01T10:00:00.000Z"},"team-2":{"pick":"A","at":"2026-12-01T10:01:00.000Z"}},"history":[]}' > $B/decisions.json
G=$(mcp get_item '{"ref":"deck:team"}' | sed 's/^ok //')
gq() { echo "$G" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s);console.log(eval(process.argv[1]))})' "$1"; }
ok "2 of 3 picked, not sent"  "$(gq 'o.picked+" "+o.sent')" "2 of 3 null"
ok "page 1: pick and note"    "$(gq 'o.pages[0].pick+" "+o.pages[0].pick_label+" "+o.pages[0].note')" "B Option B link dies in 7 days"
ok "page 3: no pick"          "$(gq 'String(o.pages[2].pick)')" "undefined"
ok "says build nothing yet"   "$(gq 'o.how_to_read_the_deck')" "Not sent yet*Build nothing*"

echo "4 · nothing reaches a session until the deck is sent"
answers() { STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE perl -e 'alarm 40; exec @ARGV' "$BIN" --background --deck-answers 2>/dev/null | grep "^$1: "; }
ok "2 pages picked: no answer"  "$(answers answers)" "answers: none"
ok "the deck is open"           "$(answers decks)" "decks: team=3p/open"
ok "Send in the app: the picks go out" "$(STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE perl -e 'alarm 40; exec @ARGV' "$BIN" --background --deck-answers --deck-send team 2>/dev/null | grep "^answers: ")" "answers: choice:team-1 choice:team-2"
ok "Send is saved on the board" "$(node -e 'const d=require(process.argv[1]+"/decisions.json");console.log(d.choices["deck:team"].pick)' $B)" "sent"
ok "next launch: still out"     "$(answers answers)" "answers: choice:team-1 choice:team-2"
ok "the deck is sent"           "$(answers decks)" "decks: team=3p/sent"
ok "get_item: sent, build it"   "$(mcp get_item '{"ref":"deck:team"}' | sed 's/^ok //' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s);console.log(o.sent+" "+o.how_to_read_the_deck.slice(0,38))})')" "20*Z The user reviewed the deck and sent it"

echo "5 · a revision keeps the picks of pages that did not change"
REV="$(page Invite 'How to invite' "$(ui)"),$(page Invite 'When does it expire?' "$(sc)")"
ok "revised"                  "$(mcp ask_deck "$(deck "$REV")" | head -1)" "ok revised deck team: 2 pages in 1 topics (Invite 2)"
ok "dropped page is gone"     "$(q 'b.decisions.map(d=>d.id).join(" ")')" "old-choice team-1 team-2"
ok "unchanged page: pick kept"   "$(q 'String(b.decisions[1].revisedAt)')" "undefined"
ok "changed page: asked again"   "$(q 'b.decisions[2].revisedAt>d.choices["team-2"].at')" "true"
ok "the deck is open again"   "$(mcp get_item '{"ref":"deck:team"}' | sed 's/^ok //' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s);console.log(o.picked+" "+o.sent)})')" "1 of 2 null"
ok "a page revised alone stays in the deck" "$(mcp ask_choice "{\"decision\":{\"id\":\"team-1\",\"title\":\"How to invite (more)\",\"options\":$(ui)}}" | head -1) $(q 'b.decisions[1].deck+"/"+b.decisions[1].topic')" "ok revised team-1 team/Invite"

echo "6 · board.mjs deck (cloud runs, no app)"
fresh; echo "$(deck "$(page Invite 'How to invite' "$(sc)"),$(page Notify 'Who hears it' "$(sc)"),$(page Notify 'Digest or live' "$(sc)")")" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.stringify({...JSON.parse(s).deck,from:"request:r2"})))' > $T/deck.json
ok "added"                    "$(node $B/board.mjs deck $T/deck.json 2>&1)" "added deck team: 3 pages in 2 topics*"
ok "same shape as the app's"  "$(q 'b.decks[0].from+" "+b.decks[0].topics.map(t=>t.name+":"+t.pages.join("+")).join(" ")+" "+b.decisions[3].deck+"/"+b.decisions[3].topic+" "+b.decisions[3].options[1].proto')" "request:r2 Invite:team-1 Notify:team-2+team-3 team/Notify protos/team-3.html?v=B"
H=$(md5 -q $B/board.json)
node -e 'const d=require(process.argv[1]);d.pages[1].options[0]={id:"A",label:"A",rec:true,pros:["x"],cons:["y"],mock:"<div>words</div>"};require("fs").writeFileSync(process.argv[1],JSON.stringify(d))' $T/deck.json
ok "refuses an option without a visual" "$(node $B/board.mjs deck $T/deck.json 2>&1 | tr '\n' ' ')" "Deck not added:*page 2, option A: no visual*"
ok "board unchanged"          "$(md5 -q $B/board.json)" "$H"
fi
if part phone; then
echo "7 · from the iPhone: picks and Confirm come in through the board's inbox"
fresh
mcp ask_deck "$(deck "$THREE")" >/dev/null
git init -q --bare $T/origin.git
( cd $T/p && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -q -m board && git remote add origin $T/origin.git && git push -q origin main ) 2>/dev/null
# What the phone writes (GitHubSync.swift → BoardSync.inbox), pushed straight to the remote as the phone does.
phone() {
  git clone -q $T/origin.git $T/phone 2>/dev/null; mkdir -p $T/phone/.steerify/inbox
  echo "{\"steerify\":1,\"device\":\"Test iPhone\",\"items\":[$1]}" > $T/phone/.steerify/inbox/test-iphone.json
  ( cd $T/phone && git add -A && git -c user.name=t -c user.email=t@t commit -q -m "iPhone: waiting for the Mac" && git push -q origin main ) 2>/dev/null
  rm -rf $T/phone
}
inbox() { STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE perl -e 'alarm 60; exec @ARGV' "$BIN" --background --scratch-writes --dry-sessions --deck-answers --deck-inbox 2>/dev/null | grep "^$1: "; }
P1='{"id":"11111111-0000-0000-0000-000000000001","kind":"pick","ref":"team-1","pick":"B","note":"link dies in 7 days","at":"2026-12-10T10:00:00Z"}'
P2='{"id":"11111111-0000-0000-0000-000000000002","kind":"pick","ref":"team-3","pick":"A","note":"","at":"2026-12-10T10:01:00Z"}'
P3='{"id":"11111111-0000-0000-0000-000000000003","kind":"deckSend","ref":"team","pick":"sent","note":"start with the invite","label":"Team boards","at":"2026-12-10T10:02:00Z"}'
phone "$P1,$P2"
ok "iPhone picks 2 pages: no answer yet"  "$(inbox answers)" "answers: none"
ok "the picks are on the board"           "$(q '[d.choices["team-1"].pick,d.choices["team-1"].note,d.choices["team-3"].pick,!!d.choices["deck:team"]].join("|")')" "B|link dies in 7 days|A|false"
phone "$P1,$P2,$P3"
ok "iPhone confirms: the picks go out"    "$(inbox answers)" "answers: choice:team-1 choice:team-3"
ok "Confirm is saved with its note"       "$(q '[d.choices["deck:team"].pick,d.choices["deck:team"].note].join("|")')" "sent|start with the invite"
ok "the Mac told the phone: all applied"  "$(git -C $T/origin.git show main:.steerify/inbox-applied.json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).items;console.log(Object.values(o).filter(x=>x.ok).length)})')" "3"
fresh
mcp ask_deck "$(deck "$THREE")" >/dev/null
rm -rf $T/origin.git; git init -q --bare $T/origin.git
( cd $T/p && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -q -m board && git remote add origin $T/origin.git && git push -q origin main ) 2>/dev/null
phone "$P3"
ok "Confirm with nothing picked: refused"  "$(inbox decks)" "decks: team=3p/open"

fresh; mcp ask_deck "$(deck "$THREE")" >/dev/null
echo '{"choices":{"team-1":{"pick":"A","mix":["B"],"at":"2026-12-01T10:00:00.000Z"}},"history":[]}' > $B/decisions.json
rm -rf $T/origin.git; git init -q --bare $T/origin.git
( cd $T/p && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -q -m board && git remote add origin $T/origin.git && git push -q origin main ) 2>/dev/null
phone "$P1"
inbox answers >/dev/null
ok "iPhone picks the blended option: no mix left" "$(q 'd.choices["team-1"].pick+"/"+d.choices["team-1"].mix')" "B/undefined"
fi
if part keys || part flow; then
echo "8 · the keys: ↑ ↓ options, ↩ pick, B blend in (an invisible window takes them)"
fresh
mcp ask_deck "$(deck "$THREE")" >/dev/null
# Keys on the first page (A suggested): "^" / "|" = ↑ / ↓, "=" = ↩. $1 = the keys, $2 = the answer before.
keys() {
  echo "{\"choices\":{\"team-1\":$2},\"history\":[]}" > $B/decisions.json
  STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE perl -e 'alarm 45; exec @ARGV' "$BIN" --background --project decktest --tab choice --open-deck team 0 --keys "$1" 4.5 --snapshot $T/keys.png 9 >/dev/null 2>&1
  q '(x=>x.pick+(x.mix?"+"+x.mix:""))(d.choices["team-1"]||{})'
}
if part keys; then
A1='{"pick":"A","at":"2026-12-01T10:00:00.000Z"}'
ok "↓ then ↩ picks B"                     "$(keys '|=' '{}')" "B"
ok "↓ then B blends it into A"            "$(keys '|b' $A1)" "A+B"
ok "B again takes it out"                 "$(keys '|bb' $A1)" "A"
ok "a blended option you pick leaves the mix" "$(keys '|b=' $A1)" "B"
ok "↑ goes round to the last option"      "$(keys '^b' $A1)" "A+B"
ok "B without a pick does nothing"        "$(keys '|b' '{}')" "undefined"
ok "get_item: pick and mix"               "$(keys '|b' $A1 >/dev/null; mcp get_item '{"ref":"deck:team"}' | sed 's/^ok //' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const p=JSON.parse(s).pages[0];console.log(p.pick+" + "+p.mix)})')" "A + B"
fi
if part flow; then
# ↩ carries you to the end (request r261221-153522): pick, next page, after the last page Review, ↩ there confirms.
flow() {
  echo '{"choices":{},"history":[]}' > $B/decisions.json
  STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE perl -e 'alarm 45; exec @ARGV' "$BIN" --background --project decktest --tab choice --open-deck team 0 --keys "$1" 4.5 --snapshot $T/flow.png 9 >/dev/null 2>&1
  q '["team-1","team-2","team-3"].map(id=>(d.choices[id]||{}).pick||"-").join(" ")+" · "+((d.choices["deck:team"]||{}).pick||"open")'
}
ok "↩ ↩ ↩ picks every page in turn"       "$(flow '===')" "A A A · open"
ok "↩ on Review confirms the deck"        "$(flow '====')" "A A A · sent"
ok "↓ ↩ then ↩: the next page, not the same" "$(flow '|==')" "B A - · open"
# DECK_SHOTS=<folder>: keep pictures of the last page and of Review (for the To test card).
if [ -n "$DECK_SHOTS" ]; then
  flow '==' >/dev/null; cp $T/flow.png $DECK_SHOTS/deck-last-page.png
  flow '===' >/dev/null; cp $T/flow.png $DECK_SHOTS/deck-review.png
fi
fi
fi

echo; echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
