#!/bin/zsh
# Test Mac: pairing, the testing branch, and a job from one Steerify to another (two processes on this Mac, over
# 127.0.0.1, a stand-in for Claude). No window, nothing on the network, nothing in the Keychain, throwaway repos.
#   scripts/test-mac-test.sh            build, then test
#   scripts/test-mac-test.sh --no-build
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$PWD/.build/debug/SteerApp   # not asked to swift: it would wait for another session's build
T=$(mktemp -d); T=${T:A}; SUITE=com.frenkfiore.steerify.testmactest.$$
PIDS=()
cleanup() { for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf $T; for s in desk station evil; do defaults delete $SUITE.$s >/dev/null 2>&1; done }
trap cleanup EXIT INT TERM
PASS=0; FAIL=0
ok() { if [[ "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }

echo "1 · pairing, messages, what a Test Mac accepts"
"$BIN" --background --testmac-check > $T/check.txt; ok "all checks" "$?" 0; grep -E "FAIL" $T/check.txt; echo "        $(grep -c '  ok ' $T/check.txt) checks"

export GIT_CONFIG_GLOBAL=$T/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global user.name Test; git config --global user.email test@example.com; git config --global init.defaultBranch main; git config --global advice.detachedHead false
git init -q --bare $T/origin.git; git init -q $T/app; cd $T/app
printf 'one\ntwo\nthree\n' > list.txt; echo .env > .gitignore; echo hello > README.md; git add .; git commit -qm base; git remote add origin $T/origin.git; git push -q origin main
mkdir -p $T/board; echo '{"steerify":1,"id":"t","name":"T","repos":[],"release":{"repos":{"app":{"branch":"main"}}}}' > $T/board/steerify.json
export STEERIFY_TESTMAC_LOOPBACK=$((20000 + RANDOM % 20000)) STEERIFY_TESTMAC_CLAUDE=$T/claude
cat > $T/claude <<'C'
#!/bin/zsh
cat > /dev/null
[ -n "$STEERIFY_BOARD$STEERIFY_TESTMAC_DIR" ] && exit 9      # nothing of Steerify's own leaks into the test
[ -z "$STEERIFY_TEST_OUT" ] && { echo ok; exit 0; }      # the checklist's question
say() { echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Bash\",\"input\":{\"description\":\"$1\"}}]}}"; }
cp list.txt "$STEERIFY_TEST_OUT/list.txt"; ls -a > "$STEERIFY_TEST_OUT/files.txt"
echo 1 > "$STEERIFY_TEST_OUT/step"; say "first"; head -c 3000000 /dev/urandom > "$STEERIFY_TEST_OUT/1.png"; shasum "$STEERIFY_TEST_OUT/1.png" | cut -d' ' -f1 > "$STEERIFY_TEST_OUT/sum.txt"
[ -f SLOW ] && { exec sleep 30; }
echo 2 > "$STEERIFY_TEST_OUT/step"; say "second"; sleep 0.3
echo '{"summary":"one is off","steps":[{"text":"a","ok":true,"img":"1.png"},{"text":"b","ok":false,"note":"no"}]}' > "$STEERIFY_TEST_OUT/result.json"
echo '{"type":"result","result":"done"}'
C
chmod +x $T/claude
# What the desk tells the Test Mac: a repo it can open that asks for node, and one that is not there.
mkdir -p $T/ws $T/gone; echo '{}' > $T/app/package.json; git -C $T/app add package.json; git -C $T/app commit -qm node; git -C $T/app push -q origin main
git -C $T/gone init -q; git -C $T/gone remote add origin $T/nowhere.git
echo '{"steerify":1,"id":"w","name":"W","repos":[{"name":"app","path":"../app"},{"name":"gone","path":"../gone"}]}' > $T/ws/steerify.json; echo "[\"$T/ws\"]" > $T/ws.json; export STEERIFY_WORKSPACES=$T/ws.json
# test_on_mac as a session calls it: send <item> <title> [more JSON]
send() {
  node -e 'const [t,m]=process.argv.slice(1);console.log(JSON.stringify({jsonrpc:"2.0",id:1,method:"tools/call",params:{name:"test_on_mac",arguments:{title:t,steps:["a","b"],how:"none",...JSON.parse(m)}}}))' "$2" "${3:-{\}}" \
   | STEERIFY_TESTMAC_DIR=$T/desk STEERIFY_BOARD=$T/board STEERIFY_ITEM=road:$1 STEERIFY_WORKTREE=${WT:-$T/app} "$BIN" --mcp 2>/dev/null \
   | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const r=JSON.parse(s).result;console.log((r.isError?"ERR ":"ok ")+r.content[0].text)})'
}
side() {   # side <desk|station>: starts it, orders go to $T/<side>.in, state to $T/<side>.log
  [ -p $T/$1.in ] || mkfifo $T/$1.in
  STEERIFY_TESTMAC_DIR=$T/$1 STEERIFY_TESTMAC_NAME=$([ $1 = desk ] && echo MacBook || echo Studio) STEERIFY_PREFS_SUITE=$SUITE.$1 "$BIN" --background --testmac-side $1 < $T/$1.in >> $T/$1.log 2>$T/$1.err &
  P=$!; PIDS+=$P; eval "PID_$1=$P"
  [ $1 = desk ] && exec 7> $T/desk.in || exec 8> $T/station.in
}
until_() {  # until_ <side> <pattern> [seconds]: the state line that matches, or the last one
  for i in {1..$(( ${3:-10} * 10 ))}; do L=$(tail -1 $T/$1.log 2>/dev/null); [[ "$L" == ${~2} ]] && break; sleep 0.1; done; echo "$L"
}

echo "2 · without a Test Mac"
ok "the session tests here"          "$(send due Due)" "ok No Test Mac is connected*in the background*"

echo "3 · connect with the code"
side station; side desk
S=$(until_ station "code=[0-9]*"); CODE=${${S#code=}%% *}
ok "a code is shown"                 "$CODE" "[0-9][0-9][0-9][0-9][0-9][0-9]"
echo "pair ${CODE:0:5}$(( (${CODE:5:1} + 1) % 10 ))" >&7      # only the last digit is wrong
ok "a wrong code is refused"         "$(until_ desk '*not right*')" "peer=- *not right*"
S=$(until_ station "code=[0-9]*"); ok "and a new code is shown" "$([[ ${${S#code=}%% *} != $CODE ]] && echo new)" new
CODE=${${S#code=}%% *}; echo "pair $CODE" >&7
ok "the right code connects"         "$(until_ desk 'peer=Studio link=true*')" "peer=Studio link=true station=idle*"
ok "the Test Mac knows its desk"     "$(until_ station '*peer=MacBook link=true*')" "code=- peer=MacBook link=true*"
ok "it says what it can't open"      "$(until_ station '*ready=*host:*can?t open gone*' 20)" "*claude:ok\|git:ok\|host:git:no such repo, can?t open gone\|tool:node:ok*"
ok "and your Mac knows"              "$(until_ desk '*lacks=*gone*')" "*lacks=*can?t open gone*"
ok "both keep the same key"          "$(cat $T/desk/key-* | shasum)" "$(cat $T/station/key-* | shasum)"
ok "the key is readable by you only" "$(stat -f %Lp $T/desk/key-*)" 600

# A stranger on the network who found the port: no key, or another one.
ok "a stranger with no key is refused" "$(printf 'GET / HTTP/1.0\r\n\r\n' | nc -w 2 127.0.0.1 $STEERIFY_TESTMAC_LOOPBACK | grep -ac status)" 0
mkdir $T/evil; cp $T/desk/testmac.json $T/evil/; head -c 32 /dev/urandom | base64 > "$T/evil/$(basename $T/desk/key-*)"
( sleep 2 ) | STEERIFY_TESTMAC_DIR=$T/evil STEERIFY_PREFS_SUITE=$SUITE.evil "$BIN" --background --testmac-side desk > $T/evil.log 2>/dev/null & EVIL=$!; PIDS+=$EVIL
sleep 2; ok "another key is refused"   "$(grep -c link=true $T/evil.log)|$(tail -1 $T/station.log)" "0|*link=true*"; kill $EVIL 2>/dev/null

echo "4 · a job, there and back"
cd $T/app; git checkout -qb steer/due; printf 'ONE\ntwo\nthree\n' > list.txt; git commit -qam due; echo SECRET > .env; echo half > notes.txt
R=$(send due Due)
ok "sent"                            "$R" "ok Sent to Studio*branch testing at*with due.*"
ok "it runs and comes back"          "$(until_ desk '*Due:done*')" "*jobs=Due:done/1 *"
J=$(ls -d $T/desk/jobs/*/out | head -1)
ok "the testing version was tested"  "$(head -1 $J/list.txt)" ONE
ok "a 3 MB picture arrives whole"    "$(shasum $J/1.png | cut -d' ' -f1)" "$(cat $J/sum.txt)"
ok "secrets and loose files stay"    "$(grep -cE '^(.env|notes.txt)$' $J/files.txt)" 0
echo tell >&7; sleep 0.3; ok "what the session is told" "$(grep TELL $T/desk.log | tail -1)" "*Studio finished the test \"Due\": 1 of 2 steps fine*result.json*"

echo "5 · the testing branch"
git checkout -q main; H=$(git rev-parse HEAD); git checkout -qb steer/filter; printf 'one\ntwo\nTHREE\n' > list.txt; git commit -qam filter; echo extra > new.txt; echo x >> README.md
R=$(send filter Filter '{"files":["new.txt"]}')
ok "both features are in"            "$R" "ok *with filter + due.*"
ok "uncommitted work is named"       "$R" "*NOT in the test*README.md*"
ok "merged"                          "$(git --git-dir=$T/origin.git show testing:list.txt | tr '\n' ' ')" "ONE two THREE "
ok "with the file you named"         "$(git --git-dir=$T/origin.git show testing:new.txt)" extra
ok "your checkout did not move"      "$(git branch --show-current) $(git status --porcelain | tr '\n' ' ')" "steer/filter  M README.md \?\? new.txt \?\? notes.txt "
ok "the release branch did not move" "$(git --git-dir=$T/origin.git rev-parse main)" $H
until_ desk '*Filter:done*' >/dev/null
rm new.txt notes.txt; git checkout -q README.md; git checkout -q main; git checkout -qb steer/clash; printf 'uno\ntwo\nthree\n' > list.txt; git commit -qam clash
R=$(send clash Clash)
ok "a feature that conflicts is left out" "$R" "ok *with clash + filter.*Left out*due*"
ok "never a forced push"             "$(git --git-dir=$T/origin.git log --format=%s testing | grep -c '^Testing: clash + filter\|^Testing: filter + due\|^Testing: due$')" "[3-9]"
until_ desk '*Clash:done*' >/dev/null
git push -q origin steer/due:main; git checkout -q steer/filter
R=$(send filter "Filter again"); ok "a released feature drops out" "$R|$(git for-each-ref refs/steerify/testing | grep -c /due)" "ok *with filter*Left out*clash*|0"
until_ desk '*Filter again:done*' >/dev/null
node -e 'const f=process.argv[1],o=JSON.parse(require("fs").readFileSync(f));o.release.testing={on:false};require("fs").writeFileSync(f,JSON.stringify(o))' $T/board/steerify.json
ok "one by one: a branch of its own" "$(send filter Alone)" "ok *on branch steer-test/filter at*with filter.*"
until_ desk '*Alone:done*' >/dev/null
node -e 'const f=process.argv[1],o=JSON.parse(require("fs").readFileSync(f));o.release.testing={branch:"qa"};require("fs").writeFileSync(f,JSON.stringify(o))' $T/board/steerify.json
git push -q origin main:qa; ok "somebody else's branch is left alone" "$(send filter Other)" "ERR *did not make*"
echo '{"steerify":1,"id":"t","name":"T","repos":[]}' > $T/board/steerify.json

echo "6 · stop, pause, off"
touch SLOW; git add SLOW; git commit -qm slow
send filter Slow >/dev/null; ok "it runs" "$(until_ station '*run=Slow#1*')" "*run=Slow#1*"
echo stop >&7; ok "Stop ends it there"  "$(until_ station '*run=-*')|$(until_ desk '*Slow:stopped*station=idle*' 2)" "*run=-*\|*Slow:stopped*"
echo lock >&8; until_ desk '*station=locked*' >/dev/null; send filter Shut >/dev/null
ok "locked: a countdown, not a test" "$(until_ desk '*station=locked count=[0-9]*Shut:waiting*')" "*station=locked count=[0-9]*Shut:waiting*"
echo unlock >&8; ok "unlocked: it goes there" "$(until_ station '*run=Shut*')" "*run=Shut*"
echo stop >&7; until_ desk '*Shut:stopped*station=idle*' 2 >/dev/null
send filter Again >/dev/null; until_ station '*run=Again#1*' >/dev/null
echo pause >&8; ok "Pause gives the job back" "$(until_ desk '*station=paused*Again:waiting*')" "*station=paused count=*Again:waiting*"
echo wait >&7;  ok "Cancel: it waits"  "$(until_ desk '*Again:waiting!*')" "*count=-*Again:waiting!*"
echo resume >&8; ok "back: it goes there" "$(until_ station '*run=Again*')" "*run=Again*"
kill $PID_station; ok "the Test Mac disappears" "$(until_ desk '*link=false*')" "*link=false*Again:running*"
side station; send filter Wake >/dev/null
ok "it comes back: the job starts over" "$(until_ station '*run=Again*' 15)" "*run=Again*"
kill $PID_station; until_ desk '*link=false*' >/dev/null; sleep 1
send filter Off >/dev/null
ok "off: a countdown"                "$(until_ desk '*count=[0-9]*' 8)" "*count=[0-9]*"
ok "then it runs here"               "$(until_ desk '*:here*' 14)" "*:here*"
echo tell >&7
ok "and the session hears why"       "$(until_ desk "TELL *" 3)" "TELL *can?t take the test \"*\" \(it is on the network but does not answer*\), so run it yourself*"

echo "7 · something that takes the call and never answers"
node -e 'require("net").createServer(()=>console.log("call")).listen(+process.argv[1],"127.0.0.1")' $STEERIFY_TESTMAC_LOOPBACK > $T/mute.txt & MUTE=$!; PIDS+=$MUTE
sleep 0.5; send filter Mute >/dev/null
for i in {1..200}; do [ "$(grep -c call $T/mute.txt)" -ge 2 ] && break; sleep 0.1; done
ok "it is given up and tried again"  "$([ "$(grep -c call $T/mute.txt)" -ge 2 ] && echo yes)" yes
kill $MUTE; sleep 0.3; side station; send filter Back >/dev/null
ok "and the Test Mac gets through"   "$(until_ desk '*link=true*' 15)" "*link=true*"
echo; echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
