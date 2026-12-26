#!/bin/zsh
# iPhone → GitHub → Mac, for real: taps on the app in a simulator (no window), a stand-in for GitHub, a local relay and a
# background Mac app on two throwaway projects. Your projects, settings and simulators are untouched.
#   scripts/phone-flow-test.sh [--no-build]        SIM_DEV=<id> uses a booted simulator of yours instead of making one
cd "$(dirname "$0")/.."; ROOT=$PWD
UI=$ROOT/ios/build/uitests; PIDS=()
if [ -z "$1" ]; then
  swift build >/dev/null & A=$!
  ( cd ios && xcodegen generate -q && xcodebuild -project Steerify.xcodeproj -scheme Steerify -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES build -quiet >/dev/null 2>&1 )
  wait $A || exit 1
fi
[ "$1" = --ready ] || ( cd ios/UITests && xcodegen generate -q && xcodebuild build-for-testing -project PhoneFlow.xcodeproj -scheme PhoneFlow -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath $UI ONLY_ACTIVE_ARCH=NO -quiet 2>&1 | grep -E "error:" ) 
# Two halves at the same time (PART=answers|projects runs one), each with its own simulator, boards, relay and Mac app.
if [[ -z $PART && -z $ONLY && -z $SIM_DEV ]]; then
  L=$(mktemp -d)
  PART=answers "$ROOT/scripts/phone-flow-test.sh" --ready > $L/a 2>&1 & A=$!
  PART=projects "$ROOT/scripts/phone-flow-test.sh" --ready > $L/b 2>&1 & B=$!
  wait $A; RA=$?; wait $B; RB=$?; cat $L/a $L/b; rm -rf $L; exit $(( RA || RB ))
fi
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
T=$(mktemp -d); SUITE=com.frenkfiore.steerify.flowtest.$$; RP=$((26000+$$%3000)); GP=$((RP+3000)); MADE=
trap 'kill $PIDS 2>/dev/null; [ -n "$MADE" ] && xcrun simctl delete $MADE; rm -rf $T; defaults delete $SUITE >/dev/null 2>&1' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
O=$T/github.com
project() {  # <repo> <board.json> <delivered.json> <requests.json>
  local P=$T/$1; B=$P/.steerify; mkdir -p $B/img/choices $B/img/ship $B/mockups/share-list/v1 $O/you
  cp ios/Steerify/DemoBoard/img/choices/*.png $B/img/choices/; cp ios/Steerify/DemoBoard/img/ship/*.png $B/img/ship/
  echo "{\"steerify\":1,\"id\":\"$1\",\"name\":\"$1\",\"repos\":[{\"name\":\"$1\",\"path\":\"..\"}],\"relay\":{\"url\":\"http://127.0.0.1:$RP\",\"channel\":\"flow-$1-$(openssl rand -hex 14)\"}}" > $B/steerify.json
  echo "$2" > $B/board.json; echo "$3" > $B/delivered.json; echo "$4" > $B/requests.json; echo '{"choices":{},"history":[]}' > $B/decisions.json
}
commit() { ( cd $T/$1; git add -A; git -c user.name=t -c user.email=t@t commit -qm "$2"; git push -qu origin main ) 2>/dev/null; }
init() { git init -q --bare -b main $O/you/$1.git; ( cd $T/$1; git init -q -b main; git config user.name t; git config user.email t@t; git remote add origin $O/you/$1.git ); commit $1 board; }
OPT='"options":[{"id":"A","label":"Date on each row","rec":true,"shot":"img/choices/due-dates-A.png"},{"id":"B","label":"Grouped by day","shot":"img/choices/due-dates-B.png"}]'
project tiny-todo "{\"decisions\":[{\"id\":\"due-dates\",\"title\":\"How do due dates show?\",\"why\":\"w\",\"added\":\"2026-12-20\",$OPT}],\"tracks\":[{\"name\":\"Lists\",\"objective\":\"o\",\"items\":[{\"text\":\"Share a list\",\"status\":\"todo\"}]}]}" \
  '{"items":[{"id":"first-version","title":"First version","status":"local","version":1,"area":"app","what":"- x","updated":"2026-12-20T10:00:00Z","tests":[{"label":"Add a todo","check":"It shows up","img":"img/ship/first-version-week.png"},{"label":"Open it live","check":"Same","when":"prod","url":"https://steerify.dev/"}]}]}' '{"items":[]}'
M=$T/tiny-todo/.steerify/mockups/share-list
for i in 1 2; do echo "<html><body style='background:#123;color:#fff'><h1>Screen $i</h1></body></html>" > $M/v1/$i.html; done
echo '{"id":"share-list","title":"Share a list","chapter":"Lists","versions":[{"v":1,"screens":[{"file":"v1/1.html","caption":"One","device":"phone"},{"file":"v1/2.html","caption":"Two","device":"phone"}]}]}' > $M/mockup.json
project northwind '{"decisions":[],"tracks":[{"name":"Orders","objective":"o","items":[{"text":"Export orders","status":"todo"}]}]}' '{"items":[]}' '{"items":[{"id":"r1","text":"Totals are off","kind":"fix","status":"filed","at":"2026-12-20T10:00:00Z"}]}'
rm -rf $T/northwind/.steerify/mockups; init tiny-todo; init northwind
TMPDIR=$T node scripts/fake-github.mjs $GP $O & PIDS+=$!
MONGO_URL= PORT=$RP PUSH_FILE=$T/push.json node relay/server.mjs >/dev/null & PIDS+=$!
echo "[\"$T/tiny-todo/.steerify\",\"$T/northwind/.steerify\"]" > $T/ws.json
STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE perl -e 'alarm 400; exec @ARGV' "$BIN" --background --scratch-writes --dry-sessions >$T/mac.log 2>&1 & PIDS+=$!
DEV=$SIM_DEV
if [ -z "$DEV" ]; then DEV=$(xcrun simctl create steerify-flow "iPhone 18 Pro"); MADE=$DEV; xcrun simctl boot $DEV; xcrun simctl bootstatus $DEV -b >/dev/null; fi
APP=com.frenkfiore.steerify.ios
xcrun simctl uninstall $DEV $APP 2>/dev/null; xcrun simctl install $DEV ios/build/Build/Products/Debug-iphonesimulator/Steerify.app
case $PART in answers) RUNS=(test2_answers test3_blend test4_test test5_mockup);; projects) RUNS=(test1_projects test6_request test7_reopen);; *) RUNS=(${ONLY:-test1_projects test2_answers test3_blend test4_test test5_mockup test6_request test7_reopen});; esac
[ -z "$PART$ONLY" ] && RUNS=(test1_projects test2_answers test3_blend test4_test test5_mockup test6_request test7_reopen)
RUN=$(ls $UI/Build/Products/PhoneFlow_*.xctestrun | head -1)
cp $RUN $UI/Build/Products/flow-$$.xctestrun; RUN=$UI/Build/Products/flow-$$.xctestrun
/usr/libexec/PlistBuddy -c "Add :PhoneFlow:EnvironmentVariables:GH_API string http://127.0.0.1:$GP" $RUN
xcodebuild test-without-building -xctestrun $RUN -destination "id=$DEV" -derivedDataPath $T/dd $(for t in $RUNS; do echo -only-testing:PhoneFlow/PhoneFlow/$t; done) > $T/ui.log 2>&1; rm -f $RUN
echo "On the iPhone"
for t in test1_projects:"projects sheet, Settings over a text size change" test2_answers:"pick A" test3_blend:"blend B in" test4_test:"Looks right, live test locked, OK" test5_mockup:"mockup, Looks right" test6_request:"a request to Northwind" test7_reopen:"⋯ → session in Claude"; do
  (( ${RUNS[(Ie)${t%%:*}]} )) || continue
  ok "${t#*:}" "$(grep -oE "PhoneFlow ${t%%:*}\]' (passed|failed)" $T/ui.log | tail -1 | grep -oE '(passed|failed)$')" passed
done
grep -E "error: -\[" $T/ui.log | sed 's/^.*error: /        /' | sort -u | head -8
[ -n "$KEEP" ] && { rm -rf $KEEP/flow$PART; cp -R $T $KEEP/flow$PART; xcrun simctl io $DEV screenshot $KEEP/flow$PART/end.png 2>/dev/null; cp -R $(xcrun simctl get_app_container $DEV $APP data)/Documents $KEEP/flow$PART/phone; }
[ -n "$ONLY" ] && { echo "$PASS passed, $FAIL failed"; exit $FAIL; }
echo "On the Mac"
q() { node -e 'const f=(n)=>{try{return JSON.parse(require("fs").readFileSync(process.argv[1]+"/.steerify/"+n))}catch{return {}}};const c=f("decisions.json").choices||{},r=(f("requests.json").items)||[],s=(f("starts.json").items)||[];console.log(eval(process.argv[2]))' $T/$1 "$2"; }
wait_q() { for i in {1..60}; do [[ "$(q $1 "$2")" == ${~3} ]] && break; sleep .5; done; q $1 "$2"; }
if [[ $PART != projects ]]; then
ok "pick A with B blended in" "$(wait_q tiny-todo '(c["due-dates"]||{}).pick+"+"+(c["due-dates"]||{}).mix' 'A+B')" "A+B"
ok "the test card is OK, test 1 looks right" "$(wait_q tiny-todo '(x=>x.pick+" "+JSON.stringify((x.tests||{})[0]||{}))(c["ship:first-version"]||{})' 'ok *ok*')" 'ok *ok*'
ok "the mockup is approved, version 1" "$(wait_q tiny-todo '(x=>x.pick+" v"+x.v)(c["mockup:share-list"]||{})' 'ok v1')" "ok v1"
fi; if [[ $PART != answers ]]; then
ok "the request is on Northwind's board" "$(wait_q northwind 'r.filter(x=>/VAT/.test(x.text||x.note||"")).length' 1)" 1
ok "…and not on Tiny Todo's" "$(q tiny-todo 'r.filter(x=>/VAT/.test(x.text||x.note||"")).length')" 0
ok "the session was asked to reopen, and started" "$(wait_q tiny-todo 's.map(x=>x.ref+" "+x.intent+" "+x.state).join()' '*started*')" "test:first-version discuss started"
CH=$(node -e 'console.log(require(process.argv[1]).relay.channel)' $T/tiny-todo/.steerify/steerify.json)
for i in {1..30}; do V=$(curl -s localhost:$RP/v1/c/$CH/status | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s);console.log((o.sessions||[]).map(x=>x.covers).join(" "))})'); [[ $V == *first-version* ]] && break; sleep .5; done
ok "the Mac says which cards the session covers" "$V" "*test:first-version*"
fi
[[ $PART == projects ]] && { echo "$PASS passed, $FAIL failed"; exit $FAIL; }
echo "A picture is revised"
cp ios/Steerify/DemoBoard/img/choices/due-dates-B.png $T/tiny-todo/.steerify/img/choices/due-dates-A.png
( cd $T/tiny-todo; git fetch -q; git pull -q --rebase --autostash 2>/dev/null ); commit tiny-todo "revised picture"
SIMCTL_CHILD_STEERIFY_GITHUB_TOKEN=test xcrun simctl launch --terminate-running-process $DEV $APP -githubRepo you/tiny-todo,you/northwind -githubAPI http://127.0.0.1:$GP >/dev/null
D=$(xcrun simctl get_app_container $DEV $APP data)/Documents/boards/you-tiny-todo; W=$(md5 -q $T/tiny-todo/.steerify/img/choices/due-dates-A.png)
for i in {1..40}; do [ "$(md5 -q $D/img/choices/due-dates-A.png 2>/dev/null)" = $W ] && break; sleep .5; done
ok "the phone replaces its first copy" "$(md5 -q $D/img/choices/due-dates-A.png)" $W
echo "$PASS passed, $FAIL failed"; (( FAIL == 0 ))
