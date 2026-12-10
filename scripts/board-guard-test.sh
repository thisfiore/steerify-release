#!/bin/zsh
# Board guard: the live board is never left behind in a git autostash (Sources/SteerApp/BoardGuard.swift).
# Throwaway repos in a temp folder; your projects and settings are untouched.
#   scripts/board-guard-test.sh            build, then test
#   scripts/board-guard-test.sh --no-build
cd "$(dirname "$0")/.."
[ "$1" = --no-build ] || swift build >/dev/null || exit 1
BIN=$(swift build --show-bin-path)/SteerApp
T=$(mktemp -d); SUITE=com.frenkfiore.steerify.guardtest.$$
trap 'rm -rf $T; defaults delete $SUITE >/dev/null 2>&1' EXIT
export STEERIFY_PREFS_SUITE=$SUITE GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
PASS=0; FAIL=0
ok() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok    $1"; else FAIL=$((FAIL+1)); echo "  FAIL  $1: got '$2', want '$3'"; fi }
guard() { "$BIN" --background --board-guard-check "$@" 2>/dev/null | tail -1; }
LIVE='{"items":["a: done","b: done","c: new chapter"]}'
# A Mac checkout with a live (uncommitted) board, and a remote that moved on. $1 = what the remote changed.
setup() {
  rm -rf $T/r; mkdir -p $T/r; cd $T/r
  git init -q --bare origin.git; git clone -q origin.git mac 2>/dev/null
  cd mac; git checkout -q -b main; mkdir .steerify
  echo '{"items":["a: todo","b: todo"]}' > .steerify/board.json; echo '{}' > .steerify/sessions.json; echo v1 > app.txt
  git add -A; git commit -qm init; git push -q -u origin main 2>/dev/null
  cd ..; git clone -q origin.git other 2>/dev/null; cd other
  [ $1 = board ] && echo '{"items":["a: todo","b: wip"]}' > .steerify/board.json
  echo v2 > app.txt; git commit -qam "merged PR"; git push -q 2>/dev/null
  cd ../mac; echo $LIVE > .steerify/board.json; echo '{"s":1}' > .steerify/sessions.json
}
echo "1 · Steerify's pull, the same board file changed on GitHub"
setup board; H=$(git rev-parse HEAD)
ok "pull is held"            "$(guard pull $PWD main)" "blocked .steerify/board.json"
ok "live board untouched"    "$(cat .steerify/board.json)" "$LIVE"
ok "nothing in git stash"    "$(git stash list | wc -l | tr -d ' ')" "0"
ok "main not moved"          "$(git rev-parse HEAD)" "$H"

echo "2 · Steerify's pull, GitHub changed other files only"
setup code
ok "pull goes through"       "$(guard pull $PWD main)" "pulled"
ok "code updated"            "$(cat app.txt)" "v2"
ok "live board untouched"    "$(cat .steerify/board.json)" "$LIVE"
ok "nothing in git stash"    "$(git stash list | wc -l | tr -d ' ')" "0"

echo "3 · git keeps an autostash anyway: the pull is undone"
setup board; H=$(git rev-parse HEAD)
ok "pull undone"             "$(STEERIFY_GUARD_NO_CHECK=1 guard pull $PWD main)" "rolledBack"
ok "live board untouched"    "$(cat .steerify/board.json)" "$LIVE"
ok "sessions untouched"      "$(cat .steerify/sessions.json)" '{"s":1}'
ok "nothing in git stash"    "$(git stash list | wc -l | tr -d ' ')" "0"
ok "main not moved"          "$(git rev-parse HEAD)" "$H"

echo "4 · a session pulls with --autostash (the report): warned, then restored"
setup board
ok "quiet before"            "$(guard scan $PWD/.steerify)" "none"
git pull -q --rebase --autostash origin main >/dev/null 2>&1
ok "board is broken by git"  "$(grep -c '<<<<<<<' .steerify/board.json)" "1"
ok "warning raised"          "$(guard scan $PWD/.steerify | cut -d' ' -f1,3)" "setAside .steerify/board.json,.steerify/sessions.json"
R=$(guard restore $PWD/.steerify); SAVED=${R#restored, saved in }
ok "restore works"           "${R%% *}" "restored,"
ok "live board is back"      "$(cat .steerify/board.json)" "$LIVE"
ok "sessions are back"       "$(cat .steerify/sessions.json)" '{"s":1}'
ok "replaced file was saved" "$(grep -c '<<<<<<<' "$SAVED/.steerify/board.json" 2>/dev/null)" "1"
ok "stash kept, just in case" "$(git stash list | wc -l | tr -d ' ')" "1"
ok "quiet after"             "$(guard scan $PWD/.steerify)" "none"
case "$SAVED" in */Steerify/board-backups/*) rm -rf "$SAVED";; esac

echo "5 · an old autostash from before is never reported"
setup board; git pull -q --rebase --autostash origin main >/dev/null 2>&1
defaults delete $SUITE >/dev/null 2>&1
ok "first look: quiet"       "$(guard scan $PWD/.steerify)" "none"
ok "second look: quiet"      "$(guard scan $PWD/.steerify)" "none"

echo; echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
