#!/bin/zsh
# What waits, and go (deck ios-next), for real: the jump pill, the run, pushes answered with the app closed, the widgets' list.
# Real taps in simulators of its own (no window), three throwaway projects, a local GitHub, relay and Apple, a background Mac app.
#   scripts/phone-next-test.sh [--no-build]      PART=list|run|push|widget|offline for one part · SIM_DEV=<id> uses a booted simulator of yours · SHOTS=<folder> keeps the pictures
cd "$(dirname "$0")/.."; ROOT=$PWD; UI=$ROOT/ios/build/uitests
if [ -z "$1" ]; then
  swift build >/dev/null & A=$!
  ( cd ios && xcodegen generate -q && xcodebuild -project Steerify.xcodeproj -scheme Steerify -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES build -quiet >/dev/null 2>&1
    cd UITests && xcodegen generate -q && xcodebuild build-for-testing -project PhoneFlow.xcodeproj -scheme PhoneFlow -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath $UI ONLY_ACTIVE_ARCH=NO -quiet 2>&1 | grep "error:" )
  wait $A || exit 1
fi
# One simulator for all the parts, one after the other: three at once is more than a Mac at work can take.
if [[ -z $PART ]]; then
  DEV=$SIM_DEV; MADE=; [ -z "$DEV" ] && { DEV=$(xcrun simctl create steerify-next "iPhone 18 Pro" 2>/dev/null); MADE=$DEV; trap 'xcrun simctl delete $MADE' EXIT; }
  xcrun simctl boot $DEV 2>/dev/null; xcrun simctl bootstatus $DEV -b >/dev/null
  R=0; for p in list run push widget offline; do SIM_DEV=$DEV PART=$p "$ROOT/scripts/phone-next-test.sh" --ready || R=1; done; exit $R
fi
BIN=$(swift build --show-bin-path 2>/dev/null | tail -1)/SteerApp
T=$(mktemp -d); N=$(($$%6000)); PIDS=(); MADE=; S=$T/shots; mkdir -p $S; DEV=$SIM_DEV
trap 'kill $PIDS 2>/dev/null; [ -n "$MADE" ] && xcrun simctl delete $MADE; [ -n "$SHOTS" ] && { mkdir -p $SHOTS; cp $S/*.png $T/*.log $SHOTS/ 2>/dev/null; }; rm -rf $T; defaults delete $SUITE >/dev/null 2>&1' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
if [ -z "$DEV" ]; then DEV=$(xcrun simctl create steerify-next "iPhone 18 Pro" 2>/dev/null); MADE=$DEV; xcrun simctl boot $DEV; xcrun simctl bootstatus $DEV -b >/dev/null; fi
xcrun simctl uninstall $DEV com.frenkfiore.steerify.ios 2>/dev/null
source scripts/phone-next-setup.sh
RUN=$UI/Build/Products/next-$$.xctestrun; cp $(ls -t $UI/Build/Products/PhoneFlow_*.xctestrun | head -1) $RUN
/usr/libexec/PlistBuddy -c "Add :PhoneFlow:EnvironmentVariables:GH_API string http://127.0.0.1:$GP" -c "Add :PhoneFlow:EnvironmentVariables:SHOTS string $S" $RUN
ui() { xcodebuild test-without-building -xctestrun $RUN -destination "id=$DEV" -derivedDataPath $T/dd -only-testing:PhoneFlow/PhoneNext/$1 > $T/$1.log 2>&1; }
passed() { ok "$2" "$(grep -oE "PhoneNext $1\]' (passed|failed)" $T/$1.log | tail -1 | grep -oE '(passed|failed)$')" passed; grep -E "error: -\[" $T/$1.log | sed 's/^.*error: /        /' | sort -u | head -4; }
next() { cat $(xcrun simctl get_app_container $DEV $APP groups | awk '/group.com/{print $2}')/next.json; }
until_flag() { for i in {1..240}; do [ -e $S/$1 ] && return; kill -0 $UIP 2>/dev/null || return; sleep .25; done; }
case $PART in
list)
  echo "The list"
  MAC=$(mac --jump-list 3 | grep '^jump: ' | tr ' ' '\n' | grep = | sed 's/=.*//' | tr '\n' ' ')
  ui test1_list; passed test1_list "pill 5, hold: the list, a row opens the run on it"
  ok "same things in the same order as the Mac's ⌘J" "$(sed 's/next-//g' $S/order) " "$MAC"
  ok "the widgets have it: 3 to choose, 2 to test, 1 to release" "$(next | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s),t=o.rows.filter(x=>x.ref.startsWith("test:")).length;console.log(o.rows.length-t,t,o.releases.length)})')" "3 2 1" ;;
run)
  echo "The run"
  mac >/dev/null & PIDS+=$!
  ui test2_run; passed test2_run "answer, it slides on, Undo, skip, the end"
  ok "Undo really took the first answer back" "$(wait_q nonna-says '(c["ship:read-aloud"]||{}).pick' broken)" broken
  ok "answers land on the open project" "$(wait_q tiny-todo '(c["ship:first-version"]||{}).pick+" "+(c["due-dates"]||{}).pick' 'ok A')" "ok A"
  ok "…and on one that was never opened" "$(wait_q atlas-notes '(c.search||{}).pick' A)" A
  ok "the skipped deck is untouched" "$(q nonna-says 'JSON.stringify(c["deck:onboarding"]||0)')" 0 ;;
push)
  echo "Pushes, with the app closed"
  mac >/dev/null & PIDS+=$!
  ui test3_push & UIP=$!
  until_flag go-choice; echo 300 > $T/idle
  edit nonna-says board.json "o.decisions.push({id:'colour',title:'Which colour?',why:'',added:new Date().toISOString(),$(echo $AB | sed "s/\"options\"/options/")})"
  until_flag go-test; ok "Pick B from the push is on the board" "$(wait_q nonna-says '(c.colour||{}).pick' B)" B
  edit nonna-says delivered.json "o.items.push({id:'print',title:'Print a recipe',status:'local',version:1,what:'- x',updated:new Date().toISOString(),tests:[{label:'Print it',check:'One page',img:'img/first-version-week.png'}]})"
  until_flag go-open; ok "OK from the push is on the board" "$(wait_q nonna-says '(c["ship:print"]||{}).pick' ok)" ok
  edit atlas-notes board.json "o.decisions.push({id:'photos',title:'Where do photos go?',why:'',added:new Date().toISOString(),$(echo $AB | sed "s/\"options\"/options/")})"
  until_flag go-clear; touch $T/hold
  edit tiny-todo board.json "o.decisions.push({id:'dark',title:'Dark or light?',why:'',added:new Date().toISOString(),$(echo $AB | sed "s/\"options\"/options/")})"
  for i in {1..120}; do grep '"choice:dark"' $T/apple | tail -1 > $T/dark; [ -s $T/dark ] && break; sleep .25; done; mv $T/dark $S/p.apns
  until_flag answered; rm $T/hold; ok "a push puts its card on the widgets" "$(next | grep -c 'choice:dark')" 1
  edit tiny-todo decisions.json 'o.choices.dark={pick:"A",at:new Date().toISOString()}'
  for i in {1..60}; do grep '"clear"' $T/apple | grep -q 'choice:dark' && break; sleep .5; done      # simctl can't hand on a silent push
  ok "answered on the Mac: it tells the iPhone to take the card off" "$(grep '"clear"' $T/apple | grep -c 'choice:dark')" 1
  wait $UIP; passed test3_push "hold and pick, hold and OK, tap opens that card" ;;
widget)
  echo "The widget"
  ui test4_widget; passed test4_widget "added to the home screen, a row opens that card" ;;
offline)
  echo "No signal"
  mac >/dev/null & PIDS+=$!
  ui test7_offline & UIP=$!
  until_flag go-push; echo 300 > $T/idle
  edit nonna-says board.json "o.decisions.push({id:'colour',title:'Which colour?',why:'',added:new Date().toISOString(),$(echo $AB | sed "s/\"options\"/options/")})"
  until_flag cut; kill $PIDS[1]; touch $S/is-cut
  until_flag answered-offline; ok "nothing arrived while it was cut" "$(q nonna-says '[(c.colour||{}).pick,(c["ship:read-aloud"]||{}).pick].join()')" ","
  TMPDIR=$T node scripts/fake-github.mjs $GP $O & PIDS+=$!; touch $S/is-back
  ok "back: Pick B from the push arrives" "$(wait_q nonna-says '(c.colour||{}).pick' B)" B
  ok "back: the OK from the run arrives" "$(wait_q nonna-says '(c["ship:read-aloud"]||{}).pick' ok)" ok
  wait $UIP; passed test7_offline "answered offline, from a push and in the run" ;;
lock)   # by hand: walks iOS's own editor, for pictures
  ui test5_lock; cp $S/*.txt ${SHOTS:-/tmp} 2>/dev/null; passed test5_lock "on the lock screen" ;;
bare)   # control, by hand: a held push with nothing of ours in it
  ui test6_bare; passed test6_bare "a bare push, held" ;;
esac
rm -f $RUN; echo "$PASS passed, $FAIL failed"; (( FAIL == 0 ))
