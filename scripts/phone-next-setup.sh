# Three throwaway projects (Tiny Todo, Nonna Says, Atlas Notes) behind a local GitHub, a local relay with a stand-in for
# Apple that hands the pushes to a simulator, and a background Mac app whose idle time comes from $T/idle.
# Sourced by phone-next-test.sh. Wants: T (a folder), DEV (a booted simulator), N (a number for the ports). Fills PIDS.
RP=$((30000+N*4)); GP=$((RP+1)); AP=$((RP+2)); APP=com.frenkfiore.steerify.ios; SUITE=com.frenkfiore.steerify.nexttest.$N
O=$T/github.com; I=ios/Steerify/DemoBoard/img
ago() { date -u -v-${1}H +%Y-%m-%dT%H:%M:%SZ; }
project() {  # <repo> <name> <board.json> <delivered.json>
  local B=$T/$1/.steerify; mkdir -p $B/img $O/you; cp $I/choices/*.png $I/ship/*.png $B/img/
  echo "{\"steerify\":1,\"id\":\"$1\",\"name\":\"$2\",\"repos\":[{\"name\":\"$1\",\"path\":\"..\"}],\"relay\":{\"url\":\"http://127.0.0.1:$RP\",\"channel\":\"next-$1-$(openssl rand -hex 14)\"}}" > $B/steerify.json
  echo "$3" > $B/board.json; echo "$4" > $B/delivered.json; echo '{"items":[]}' > $B/requests.json; echo '{"choices":{},"history":[]}' > $B/decisions.json
  git init -q --bare -b main $O/you/$1.git
  ( cd $T/$1; git init -q -b main; git config user.name t; git config user.email t@t; git remote add origin $O/you/$1.git; git add -A; git commit -qm board; git push -qu origin main ) 2>/dev/null
}
AB='"options":[{"id":"A","label":"Date on each row","rec":true,"shot":"img/due-dates-A.png"},{"id":"B","label":"Grouped by day","shot":"img/due-dates-B.png"}]'
project tiny-todo "Tiny Todo" "{\"focus\":[],\"tracks\":[],\"decisions\":[{\"id\":\"due-dates\",\"title\":\"How do due dates show?\",\"why\":\"Every todo can have a day now.\",\"added\":\"$(ago 1)\",$AB}]}" \
  "{\"items\":[{\"id\":\"first-version\",\"title\":\"First version: add, tick, delete\",\"status\":\"local\",\"version\":1,\"what\":\"- x\",\"updated\":\"$(ago 30)\",\"tests\":[{\"label\":\"Add a todo\",\"check\":\"It shows up in the list\",\"img\":\"img/first-version-week.png\"}]},
    {\"id\":\"clear-done\",\"title\":\"Clear done\",\"status\":\"local\",\"version\":1,\"what\":\"- x\",\"updated\":\"$(ago 50)\",\"tests\":[{\"label\":\"x\",\"check\":\"y\",\"img\":\"img/first-version-week.png\"}]}]}"
project nonna-says "Nonna Says" "{\"focus\":[\"Reading\"],\"tracks\":[{\"name\":\"Reading\",\"objective\":\"o\",\"items\":[[\"Read a recipe out loud\",\"review\",{}]]}],\"decks\":[{\"id\":\"onboarding\",\"title\":\"Onboarding in 2 pages\",\"topics\":[{\"name\":\"Start\",\"pages\":[\"on-1\",\"on-2\"]}]}],\"decisions\":[{\"id\":\"on-1\",\"title\":\"First screen?\",\"why\":\"\",\"added\":\"$(ago 2)\",\"deck\":\"onboarding\",\"topic\":\"Start\",$AB},{\"id\":\"on-2\",\"title\":\"Then what?\",\"why\":\"\",\"added\":\"$(ago 2)\",\"deck\":\"onboarding\",\"topic\":\"Start\",$AB}]}" \
  "{\"items\":[{\"id\":\"read-aloud\",\"title\":\"Recipes read out loud\",\"status\":\"local\",\"version\":1,\"what\":\"- x\",\"updated\":\"$(ago 90)\",\"road\":[\"Read a recipe out loud\"],\"tests\":[{\"label\":\"Press play\",\"check\":\"It reads step 2\",\"img\":\"img/first-version-week.png\"}]}]}"
project atlas-notes "Atlas Notes" "{\"tracks\":[],\"decisions\":[{\"id\":\"search\",\"title\":\"Where does search live?\",\"why\":\"\",\"added\":\"$(ago 100)\",$AB}]}" '{"items":[]}'
node -e 'const f=process.argv[1],o=JSON.parse(require("fs").readFileSync(f));o.choices["ship:clear-done"]={pick:"ok",v:1,at:new Date().toISOString()};require("fs").writeFileSync(f,JSON.stringify(o))' $T/tiny-todo/.steerify/decisions.json
( cd $T/tiny-todo; git commit -qam ok; git push -q ) 2>/dev/null
openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null | openssl pkcs8 -topk8 -nocrypt > $T/k.p8 2>/dev/null
TMPDIR=$T node scripts/fake-github.mjs $GP $O & PIDS+=$!
HOLD_FILE=$T/hold node relay/fake-apns.mjs $AP $DEV > $T/apple 2>/dev/null & PIDS+=$!
MONGO_URL= PORT=$RP PUSH_FILE=$T/push.json APNS_BASE=http://127.0.0.1:$AP APNS_KEY_ID=T APNS_KEY="$(base64 < $T/k.p8)" node relay/server.mjs >/dev/null & PIDS+=$!
echo "[\"$T/tiny-todo/.steerify\",\"$T/nonna-says/.steerify\",\"$T/atlas-notes/.steerify\"]" > $T/ws.json; echo 0 > $T/idle
mac() ( export STEERIFY_WORKSPACES=$T/ws.json STEERIFY_PREFS_SUITE=$SUITE STEERIFY_IDLE_FILE=$T/idle; exec perl -e 'alarm 300; exec @ARGV' "$BIN" --background --scratch-writes --dry-sessions "$@" 2>/dev/null )
edit() { node -e 'const fs=require("fs"),[f,code]=process.argv.slice(1);const o=JSON.parse(fs.readFileSync(f));eval(code);fs.writeFileSync(f+".t",JSON.stringify(o,null,1));fs.renameSync(f+".t",f)' "$T/$1/.steerify/$2" "$3"; }
q() { node -e 'const f=(n)=>{try{return JSON.parse(require("fs").readFileSync(process.argv[1]+"/.steerify/"+n))}catch{return {}}};const c=f("decisions.json").choices||{};console.log(eval(process.argv[2]))' $T/$1 "$2"; }
wait_q() { for i in {1..60}; do [[ "$(q $1 "$2")" == ${~3} ]] && break; sleep .5; done; q $1 "$2"; }
LINKS="you/tiny-todo,you/nonna-says,you/atlas-notes"
xcrun simctl install $DEV ios/build/Build/Products/Debug-iphonesimulator/Steerify.app
phone() { SIMCTL_CHILD_STEERIFY_GITHUB_TOKEN=test xcrun simctl launch --terminate-running-process $DEV $APP -githubRepo $LINKS -githubAPI http://127.0.0.1:$GP "$@" >/dev/null; }
