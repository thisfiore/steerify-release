#!/bin/zsh
# Choice topbar-pills: the top bar's status pill (usage · Test Mac · bugs · ⌘J) in the real window, in each state, and the
# bar still in place after project switches and resizes. Copies of the demo project; nothing shows on screen.
#   scripts/topbar-pill-test.sh [--no-build] [folder for the pictures]
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] && shift || STEERIFY_APP_OUT=build/test scripts/bundle.sh >/dev/null || exit 1
BIN=$PWD/"build/test/Steerify Test.app/Contents/MacOS/Steerify"; OUT=${1:-$PWD/build/topbar-pill}; mkdir -p $OUT
T=$(mktemp -d); SUITE=com.frenkfiore.steerify.pilltest.$$
trap 'for n in normal quiet needs narrow moves; do defaults delete $SUITE.$n >/dev/null 2>&1; done; rm -rf $T' EXIT
PASS=0; FAIL=0
ok() { if [[ "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1: $2"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
board() { mkdir -p $T/$1; cp -R demo/tiny-todo/.steerify $T/$1/; echo "[\"$T/$1/.steerify\"]" > $T/$1.json; }
app() { local n=$1; shift; STEERIFY_WORKSPACES=$T/$n.json STEERIFY_PREFS_SUITE=$SUITE.$n perl -e 'alarm 110; exec @ARGV' $BIN --background --dry-sessions --project tiny-todo "$@" > $T/$n.out 2>&1; }
# A state: its picture and what ⌘J says (two short runs: the picture's run quits when it is taken).
state() { local n=$1; shift; app $n "$@" --snapshot $OUT/$n.png 7; app $n "$@" --jump-list 5; }
for n in normal quiet needs narrow moves; do board $n; done
# Quiet: every choice answered, nothing to test, no deck.
node -e 'const fs=require("fs"),d=process.argv[1]+"/";const b=JSON.parse(fs.readFileSync(d+"board.json"));b.decisions=[];b.decks=[];fs.writeFileSync(d+"board.json",JSON.stringify(b));fs.writeFileSync(d+"delivered.json",JSON.stringify({items:[]}))' $T/quiet/.steerify
# Narrow: three bugs from users, so all four parts show.
node -e 'const fs=require("fs"),f=process.argv[1];const at=new Date().toISOString();fs.writeFileSync(f,JSON.stringify({items:[1,2,3].map(i=>({id:"rb"+i,at,text:"The list jumps "+i,title:"List jumps "+i,kind:"fix",status:"filed",client:"feedback",became:[],imgs:[]}))}))' $T/narrow/.steerify/requests.json
mkdir -p $T/moves2; cp -R $T/quiet/.steerify $T/moves2/; sed -i '' 's/"tiny-todo"/"second"/; s/"name": *"Tiny Todo"/"name":"A project with a long name"/' $T/moves2/.steerify/steerify.json
echo "[\"$T/moves/.steerify\",\"$T/moves2/.steerify\"]" > $T/moves.json
state normal --usage-demo --usage-week 30 --testmac-demo idle --window-width 1440 &
state quiet  --usage-demo --usage-week 30 --testmac-demo off --window-width 1440 &
state needs  --usage-demo --usage-week 88 --testmac-demo locked --stuck-session 2 --window-width 1440 &
state narrow --usage-demo --usage-week 30 --testmac-demo live --window-width 1040 &
app moves --usage-demo --testmac-demo locked --topbar-check $T/moves-r.json 5 &
wait
pill() { sed -n 's/^pill: //p' $T/$1.out; }
ok "normal day: how many wait"          "$(pill normal)" "<1->"
ok "nothing waits"                      "$(pill quiet)"  "quiet"
ok "a session stuck on you"             "$(pill needs)"  "GO"
ok "a picture of each state"            "$(ls $OUT/{normal,quiet,needs,narrow}.png 2>/dev/null | wc -l | tr -d ' ')" 4
ok "bar in place, switches + resizes"   "$(node -p 'const r=require(process.argv[1]);r.shifted+" of "+r.steps+" moved"' $T/moves-r.json 2>/dev/null)" "0 of <1-> moved"
echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
