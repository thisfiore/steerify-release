#!/bin/zsh
# The test plan (Test Mac standard): what set_test_plan accepts, and test_on_mac with a part. No window, no network,
# throwaway repos; the job is only written, nothing runs it. A few seconds; can run next to test-mac-test.sh.
#   scripts/test-plan-test.sh            build, then test
#   scripts/test-plan-test.sh --no-build
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$PWD/.build/debug/SteerApp   # not asked to swift: it would wait for another session's build
GUIDE=$PWD/skills/steerify/standards/test-mac
T=$(mktemp -d); T=${T:A}; trap 'rm -rf "${T:?}"' EXIT INT TERM
PASS=0; FAIL=0
ok() { if [[ "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
export GIT_CONFIG_GLOBAL=$T/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global user.name Test; git config --global user.email test@example.com; git config --global init.defaultBranch main
for r in web phone; do git init -q --bare $T/$r.git; git init -q $T/$r; echo $r > $T/$r/name.txt; git -C $T/$r add .; git -C $T/$r commit -qm base; git -C $T/$r remote add origin $T/$r.git; git -C $T/$r push -q origin main; done
mkdir -p $T/board $T/desk
echo '{"steerify":1,"id":"t","name":"T","repos":[{"name":"web","path":"../web"},{"name":"phone","path":"../phone"},{"name":"away","path":"../away"}],"release":{"repos":{"web":{"branch":"main"},"phone":{"branch":"main"}}}}' > $T/board/steerify.json
echo '[]' > $T/ws.json; export STEERIFY_WORKSPACES=$T/ws.json STEERIFY_TESTMAC_DIR=$T/desk STEERIFY_BOARD=$T/board STEERIFY_ITEM=road:due STEERIFY_WORKTREE=$T/web
call() { node -e 'console.log(JSON.stringify({jsonrpc:"2.0",id:1,method:"tools/call",params:{name:process.argv[1],arguments:JSON.parse(process.argv[2])}}))' "$1" "$2" | "$BIN" --mcp 2>/dev/null \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const r=JSON.parse(s).result;console.log((r.isError?"ERR ":"ok ")+r.content[0].text)})' }
plan() { node -e 'const o=JSON.parse(require("fs").readFileSync(process.argv[1]));console.log(eval("o.testPlan?.parts"+process.argv[2]))' $T/board/steerify.json "$1" }
job() { node -e 'const fs=require("fs"),d=process.argv[1]+"/jobs/";const j=fs.readdirSync(d).map(i=>JSON.parse(fs.readFileSync(d+i+"/job.json"))).find(j=>j.title===process.argv[2]);console.log([j.repo,j.how,j.steps.join("+"),!!j.film].join("|"))' $T/desk "$1" }
WEB='{"name":"Local web","id":"web","repo":"web","how":"npm run dev","place":"testmac","steps":["Open it","Sign in"]}'
PHONE='{"name":"iOS app","id":"ios","repo":"phone","how":"npm run ios","place":"testmac","film":true}'
SITE='{"name":"Site","id":"site","repo":"web","how":"open localhost","place":"here"}'
SPEED='{"name":"Speed","id":"speed","repo":"web","how":"perf.sh","place":"testmac","when":"before-release","steps":["9 timings"]}'

echo "1 · the plan"
ok "a part without a plan"        "$(call test_on_mac '{"title":"A","part":"web"}')" "ERR *no test plan*"
ok "a wrong place is refused"     "$(call set_test_plan '{"parts":[{"name":"X","how":"x","place":"there"}]}')" "ERR *place is testmac or here"
ok "no command is refused"        "$(call set_test_plan '{"parts":[{"name":"X","place":"here"}]}')" "ERR *how is missing*"
ok "an unknown repo is refused"   "$(call set_test_plan '{"parts":[{"name":"X","how":"x","place":"here","repo":"nope"}]}')" "ERR *no repo nope*"
ok "a release check needs steps"  "$(call set_test_plan '{"parts":[{"name":"X","how":"x","place":"testmac","when":"release"}]}')" "ERR *needs its steps*"
ok "twice the same part"          "$(call set_test_plan "{\"parts\":[$WEB,$WEB]}")" "ERR *two parts*"
ok "a refused plan writes nothing" "$(plan '')" undefined
ok "a good plan is saved"         "$(call set_test_plan "{\"parts\":[$WEB,$PHONE,$SITE,$SPEED]}")" "ok *speed · Speed · Test Mac · before-release*"
ok "the rest of the file stays"   "$(node -p "const o=require('$T/board/steerify.json');[o.repos.length,o.release.repos.web.branch]+''")" "3,main"
node -e 'const f=process.argv[1],o=JSON.parse(require("fs").readFileSync(f));Object.assign(o.testPlan.parts[0],{place:"here",byUser:true});require("fs").writeFileSync(f,JSON.stringify(o,null,1))' $T/board/steerify.json
R=$(call set_test_plan "{\"parts\":[$WEB,$PHONE,$SITE,$SPEED]}")
ok "the Mac you picked stays"     "$R|$(plan '[0].place')" "ok *picked the Mac for: Local web*|here"

echo "2 · sending a part"
ok "no Test Mac: test here"       "$(call test_on_mac '{"title":"A","part":"ios","steps":["Open"]}')" "ok No Test Mac*"
echo '{"me":"D","desk":{"id":"S","name":"Studio","at":"2026-12-24"}}' > $T/desk/testmac.json
ok "a part of this Mac stays"     "$(call test_on_mac '{"title":"A","part":"site","steps":["Open"]}')" "ok Site is tested on this Mac*How: open localhost"
ok "an unknown part lists them"   "$(call test_on_mac '{"title":"A","part":"tv"}')" "ERR No part tv*ios · iOS app*"
ok "no steps anywhere"            "$(call test_on_mac '{"title":"A","part":"ios"}')" "ERR *no standard steps*"
ok "without a part, how is needed" "$(call test_on_mac '{"title":"A","steps":["Open"]}')" "ERR how is required*"
ok "its own steps are used"       "$(call test_on_mac '{"title":"Speed","part":"speed"}')|$(job Speed)" "ok Sent to Studio*|web|perf.sh|9 timings|false"
ok "another repo of the project"  "$(call test_on_mac '{"title":"Phone","part":"ios","steps":["Open"]}')|$(job Phone)" "ok Sent to Studio*|phone|npm run ios|Open|true"
ok "what the session says wins"   "$(call test_on_mac '{"title":"Own","part":"speed","steps":["Mine"],"how":"mine.sh"}')|$(job Own)" "ok *|web|mine.sh|Mine|false"
ok "as before, without a plan"    "$(call test_on_mac '{"title":"Old","steps":["Open"],"how":"x"}')|$(job Old)" "ok *|web|x|Open|false"

echo "3 · the standard's files"
ok "the card reads"               "$(node -p "const s=require('$GUIDE/standard.json');[s.id,s.installed,s.youGet.length]+''")" "test-mac,testPlan.parts,4"
ok "the guide names real tools"   "$(for t in set_test_plan test_on_mac set_release_config update_request; do grep -q $t $GUIDE/INSTALL.md && grep -q "\"name\": \"$t\"" Sources/SteerApp/MCP.swift && printf y; done)" yyyy
echo; echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
