#!/bin/zsh
# When the iPhone rings (deck ios-next): Mac → relay → a stand-in for Apple, on a throwaway board and repo. ~25 s, no window.
#   scripts/phone-push-test.sh [--no-build]        both parts at the same time
#   PUSH_PART=away|down scripts/phone-push-test.sh --no-build    one of them
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
if [[ -z $PUSH_PART ]]; then
  L=$(mktemp -d)
  PUSH_PART=away "$0" --no-build > $L/a 2>&1 & A=$!
  PUSH_PART=down "$0" --no-build > $L/b 2>&1 & D=$!
  wait $A; RA=$?; wait $D; RD=$?
  cat $L/a $L/b; rm -rf $L; exit $(( RA || RD ))
fi
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
ROOT=$PWD; T=$(mktemp -d); SUITE=com.frenkfiore.steerify.pushtest.$$; RP=$((20000+($$%5000)*4)); AP=$((RP+1)); PIDS=()
trap 'kill $PIDS 2>/dev/null; rm -rf $T; defaults delete $SUITE >/dev/null 2>&1' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
# A project whose origin reads like GitHub and is a folder here
P=$T/p; B=$P/.steerify; O=$T/github.com/you/tiny-todo.git; CH=ch-$(openssl rand -hex 16); TOK=$(openssl rand -hex 32)
mkdir -p $B/img $O; git init -q --bare -b main $O
cp $ROOT/ios/Steerify/DemoBoard/img/choices/*.png $ROOT/ios/Steerify/DemoBoard/img/ship/*.png $B/img/
echo "{\"steerify\":1,\"id\":\"pushtest\",\"name\":\"Tiny Todo\",\"repos\":[],\"relay\":{\"url\":\"http://127.0.0.1:$RP\",\"channel\":\"$CH\"}}" > $B/steerify.json
edit() { node -e 'const fs=require("fs"),[f,code]=process.argv.slice(1);const o=JSON.parse(fs.readFileSync(f));eval(code);fs.writeFileSync(f+".t",JSON.stringify(o,null,1));fs.renameSync(f+".t",f)' "$B/$1" "$2"; }
C='(id,title)=>({id,title,why:"w",added:"2026-12-24",options:[{id:"A",label:"Date on each row",rec:true,shot:"img/due-dates-A.png"},{id:"B",label:"Grouped by day",shot:"img/due-dates-B.png"}]})'
echo '{"decisions":[],"tracks":[]}' > $B/board.json; echo '{"items":[]}' > $B/delivered.json; echo '{"choices":{},"history":[]}' > $B/decisions.json
edit board.json "o.decisions.push(($C)('old','Was here before'))"
(cd $P && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -qm b && git remote add origin $O && git push -qu origin main && git config user.name t && git config user.email t@t)
# Apple's stand-in and the relay
openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null | openssl pkcs8 -topk8 -nocrypt > $T/k.p8 2>/dev/null
node relay/fake-apns.mjs $AP > $T/apple & PIDS+=$!
relay() { MONGO_URL= PORT=$RP PUSH_FILE=$T/push.json APNS_BASE=http://127.0.0.1:$AP APNS_KEY_ID=T APNS_KEY="$(base64 < $T/k.p8)" node relay/server.mjs >/dev/null & RPID=$!; PIDS+=$RPID; }
relay; for i in {1..30}; do curl -sf localhost:$RP/health >/dev/null && break; sleep .1; done
curl -s localhost:$RP/v1/c/$CH/phone -H 'content-type: application/json' -d "{\"token\":\"$TOK\",\"env\":\"dev\"}" >/dev/null
echo "[\"$B\"]" > $T/ws.json; echo 0 > $T/idle
STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE STEERIFY_IDLE_FILE=$T/idle perl -e 'alarm 90; exec @ARGV' "$BIN" --background --scratch-writes --dry-sessions >/dev/null 2>&1 & PIDS+=$!
got() { grep -c "$1" $T/apple; }                        # pushes with these words
wait_for() { for i in {1..${2:-60}}; do (( $(got "$1") > ${3:-0} )) && break; sleep .25; done; got "$1"; }
last() { grep "$1" $T/apple | tail -1 | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s||"{}");console.log(eval(process.argv[1]))})' "$2"; }
for i in {1..60}; do defaults read $SUITE phonePush >/dev/null 2>&1 && break; sleep .25; done

if [[ $PUSH_PART == away ]]; then
echo "At the Mac"
edit board.json "o.decisions.push(($C)('due-dates','How do due dates show?'))"
sleep 6; ok "a new choice does not ring" "$(got title)" 0
echo "You walk away"
echo 200 > $T/idle
ok "the unanswered toast becomes a push" "$(wait_for 'How do due dates')" 1
ok "one line under the title" "$(last 'due dates' 'o.aps.alert.body')" "Tiny Todo · choice, 2 options"
ok "both options, with pictures" "$(last 'due dates' 'o.s.options.map(x=>x.id+(x.rec?"*":"")+(x.img?"+":"")).join(" ")')" "A\*+ B+"
ok "its pictures are on GitHub" "$(for f in $(last 'due dates' 'o.s.options.map(x=>x.img).join(" ")'); do git -C $O cat-file -s steerify-pictures:.steerify/$f 2>/dev/null >/dev/null && echo -n y; done)" yy
ok "the card is on GitHub before it rings" "$(git -C $O show main:.steerify/board.json | grep -c 'How do due dates')" 1
ok "what was waiting before stays quiet" "$(got 'Was here before')" 0
T1='{id:"first",title:"First version",status:"local",version:V,updated:new Date().toISOString(),what:"- x",tests:[{label:"Add a todo",check:"It shows up",img:"img/first-version-week.png"}]}'
edit delivered.json "o.items=[${T1/V/1}]"
ok "away: a test rings" "$(wait_for 'ready to test')" 1
ok "one step: its OK is on the push" "$(last 'ready to test' 'o.aps.category+" "+o.s.check')" "STEER_TEST Add a todo: It shows up"
edit delivered.json "o.items=[${T1/V/2}]"
ok "the next version rings again" "$(wait_for 'new version to test')" 1
echo "Answered on the Mac"
edit decisions.json 'o.choices["due-dates"]={pick:"A",at:new Date().toISOString()}'
ok "its push goes away" "$(wait_for '"clear"' > /dev/null; last '"clear"' 'o.s.clear.join()+" badge "+o.aps.badge')" "choice:due-dates badge 2"
else
echo "The relay is down for a moment"
echo 200 > $T/idle
edit board.json "o.decisions.push(($C)('due-dates','How do due dates show?'))"
ok "away: a choice rings" "$(wait_for 'How do due dates')" 1
kill $RPID; sleep .5
edit board.json "o.decisions.push(($C)('colour','Which colour?'))"; sleep 5; relay
ok "it rings when the relay is back" "$(wait_for 'Which colour' 80)" 1
fi
ok "nothing rang twice" "$(grep -o '"title":"[^"]*","body":"[^"]*"' $T/apple | sort | uniq -d | wc -l | tr -d ' ')" 0
echo "$PASS passed, $FAIL failed"; (( FAIL == 0 ))
