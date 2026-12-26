#!/bin/zsh
# The checks before a release, and of the release, from one Steerify to another (two processes on this Mac over 127.0.0.1,
# a stand-in for Claude). No window, no network, nothing in the Keychain, throwaway repos. Can run next to the other two.
#   scripts/ship-checks-test.sh            build, then test
#   scripts/ship-checks-test.sh --no-build
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$PWD/.build/debug/SteerApp; T=$(mktemp -d); T=${T:A}; SUITE=com.frenkfiore.steerify.shipchecks.$$; PIDS=()
cleanup() { for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf "${T:?}"; for s in desk station; do defaults delete $SUITE.$s >/dev/null 2>&1; done }
trap cleanup EXIT INT TERM
PASS=0; FAIL=0
ok() { if [[ "$2" == ${~3} ]]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
export GIT_CONFIG_GLOBAL=$T/gitconfig GIT_CONFIG_NOSYSTEM=1 STEERIFY_TESTMAC_LOOPBACK=$((40000 + RANDOM % 20000)) STEERIFY_TESTMAC_CLAUDE=$T/claude STEERIFY_WORKSPACES=$T/ws.json
git config --global user.name Test; git config --global user.email test@example.com; git config --global init.defaultBranch main
echo '[]' > $T/ws.json; git init -q --bare $T/app.git; git init -q $T/app; echo released > $T/app/a.txt; git -C $T/app add .; git -C $T/app commit -qm base; git -C $T/app remote add origin $T/app.git; git -C $T/app push -q origin main
# Another feature in test, and a commit on main not pushed yet: the first must not be in the check, the second must.
git -C $T/app update-ref refs/steerify/testing/other $(git -C $T/app commit-tree $(git -C $T/app hash-object -t tree -w /dev/null) -p main -m other)
echo local > $T/app/b.txt; git -C $T/app add .; git -C $T/app commit -qm local; echo loose > $T/app/c.txt
cat > $T/claude <<'C'
#!/bin/zsh
IN=$(cat); [ -z "$STEERIFY_TEST_OUT" ] && { echo ok; exit 0; }
ls | tr '\n' ' ' > "$STEERIFY_TEST_OUT/files.txt"; print -r -- "$IN" > "$STEERIFY_TEST_OUT/brief.txt"; echo 1 > "$STEERIFY_TEST_OUT/step"
[[ "$IN" == *SLOW* ]] && exec sleep 30
OKS=true; [[ "$IN" == *BREAKS* ]] && OKS=false
echo "{\"summary\":\"s\",\"steps\":[{\"text\":\"Scroll\",\"ok\":$OKS,\"note\":\"41 ms\"}]}" > "$STEERIFY_TEST_OUT/result.json"
C
chmod +x $T/claude
board() { mkdir -p $T/$1; echo "{\"steerify\":1,\"id\":\"t\",\"name\":\"T\",\"repos\":[{\"name\":\"app\",\"path\":\"../app\"}],\"products\":[{\"id\":\"mac\"},{\"id\":\"web\"}],\"testPlan\":{\"parts\":[$2]}}" > $T/$1/steerify.json }
part() { echo "{\"id\":\"$1\",\"name\":\"$1\",\"product\":\"${4:-mac}\",\"how\":\"$2\",\"steps\":[\"Scroll\"],\"place\":\"testmac\",\"when\":\"$3\"}" }
board good "$(part speed fine before-release),$(part views fine before-release),$(part site BREAKS before-release web),$(part app BREAKS feature),$(part install fine release)"
board bad  "$(part speed BREAKS before-release),$(part views fine before-release),$(part install BREAKS release)"
board slow "$(part speed SLOW before-release)"
side() { mkfifo $T/$1.in 2>/dev/null
  STEERIFY_TESTMAC_DIR=$T/$1 STEERIFY_TESTMAC_NAME=$1 STEERIFY_PREFS_SUITE=$SUITE.$1 "$BIN" --background --testmac-side $1 < $T/$1.in >> $T/$1.log 2>/dev/null & PIDS+=$!; eval "PID_$1=$!"
  [ $1 = desk ] && exec 7> $T/desk.in || exec 8> $T/station.in }
has() { for i in {1..$(( ${3:-15} * 10 ))}; do L=$(grep -E "$2" $T/$1.log | tail -1); [ -n "$L" ] && break; sleep 0.1; done; echo "$L" }
out() { ls -t $T/desk/jobs/*/job.json | while read f; do [ "$(node -p "require('$f').title")" = "$1" ] && { echo ${f:h}/out; break; }; done }

side station; side desk; S=$(has station 'code=[0-9]'); echo "pair ${${S#code=}%% *}" >&7
ok "connected"                          "$(has desk 'link=true station=idle')" "*link=true*"
echo "gate $T/good mac" >&7
ok "all pass: it can ship"              "$(has desk '^GATE')" "GATE passed speed=passed views=passed"
O=$(out "speed · before the release")
ok "exactly what ships: main as it is"  "$(cat $O/files.txt)" "a.txt b.txt "
ok "main on origin did not move"        "$(git -C $T/app.git log --format=%s -1 main)" base
ok "it has its own branch"              "$(git -C $T/app.git for-each-ref --format='%(refname:short)' | tr '\n' ' ')" "main steer-test/release-mac "
echo "gate $T/bad mac" >&7
ok "one fails: it stops, and says why"  "$(has desk '^GATE failed')" "GATE failed speed=failed\(Scroll: 41 ms\) views=passed"
echo "released $T/good mac" >&7
ok "the release is tested"              "$(has desk '^RELEASED passed')" "RELEASED passed install · v2"
ok "it knows both versions"             "$(grep -c 'just released: v2 (the one before: v1)' "$(out 'install · v2')/brief.txt")" 1
echo "released $T/bad mac" >&7
ok "a broken release is said"           "$(has desk '^RELEASED failed')" "RELEASED failed install · v2"
busy() { for i in {1..100}; do [[ "$(tail -1 $T/station.log)" == *run=speed* ]] && return; sleep 0.1; done }
echo "gate $T/slow mac" >&7; busy; echo drop >&7
ok "Stop ends it there"                 "$(has desk '^DROPPED')|$(has desk 'speed · before the release:stopped')" "DROPPED 0|*stopped*"
N=$(ls $T/desk/jobs | wc -l); echo "gate $T/slow mac" >&7; sleep 0.05; echo drop >&7; sleep 2
ok "Stop while it is being sent"        "$(ls $T/desk/jobs | wc -l)" "$N"
echo "gate $T/slow mac" >&7; busy; echo pause >&8
ok "the Test Mac goes: it runs here"    "$(has desk '^GATE here' 20)" "GATE here speed=here*"
echo "move $T/good speed here" >&7
ok "This Mac, picked in the Release tab" "$(has desk '^MOVED')|$(node -p "const j=require('$T/good/steerify.json'),p=j.testPlan.parts;[p[0].place,p[0].byUser,p[1].place,p.length,j.products.length]+''")" "MOVED\|here,true,testmac,5,2"
echo; echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
