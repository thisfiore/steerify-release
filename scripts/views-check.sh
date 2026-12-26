#!/bin/zsh
# Views check: every main view opened and used like a person (Sources/SteerApp/ViewsCheck.swift), on a copy of this
# project's real board and on the demo. Stops the release if a view gets stuck, crashes or does not finish.
#   scripts/views-check.sh               build, then check every view
#   scripts/views-check.sh --no-build    use build/Steerify.app as it is
#   scripts/views-check.sh choice road   only those views
#   STEERIFY_VIEWS_TAG=a scripts/views-check.sh --no-build test    own settings and folder, so parts can run side by side
#   STEERIFY_VIEWS_BOARDS="/path/a/.steerify /path/b/board" scripts/views-check.sh   other boards too (copies, nothing is written)
# A stuck view leaves what it was doing and a sample of the app in build/views-check/.
# Runs as test copies (--background, own settings, copied boards): your projects, sessions and settings are untouched.
set -e
setopt null_glob
cd "$(dirname "$0")/.."
BUILD=1; VIEWS=()
for a in "$@"; do case $a in --no-build) BUILD=0;; *) VIEWS+=($a);; esac; done
(( ${#VIEWS} )) || VIEWS=(ready test choice road task release search request)
BIN=${STEERIFY_VIEWS_BIN:-build/Steerify.app/Contents/MacOS/Steerify}
[ $BUILD = 1 ] && scripts/bundle.sh >/dev/null
[ -x $BIN ] || { echo "no $BIN"; exit 1; }
OUT=$PWD/build/views-check${STEERIFY_VIEWS_TAG:+-$STEERIFY_VIEWS_TAG}; rm -rf $OUT; mkdir -p $OUT
TMP=$(mktemp -d)
SUITE=com.frenkfiore.steerify.viewscheck${STEERIFY_VIEWS_TAG:+.$STEERIFY_VIEWS_TAG}
trap 'rm -rf $TMP; defaults delete $SUITE >/dev/null 2>&1 || true' EXIT
export STEERIFY_WORKSPACES=$TMP/ws.json STEERIFY_PREFS_SUITE=$SUITE STEERIFY_SHOTS_DIR=$TMP/shots
mkdir -p $TMP/shots

# Copies: the boards are read and written there, pictures are linked.
BOARDS=($PWD/.steerify $PWD/demo/tiny-todo/.steerify ${=STEERIFY_VIEWS_BOARDS:-})
IDS=(); PATHS=()
for b in $BOARDS; do
  [ -f $b/steerify.json ] || { echo "no board at $b"; exit 1; }
  d=$TMP/${#PATHS}/${b:t}; mkdir -p $d
  rsync -a --exclude img --exclude protos $b/ $d/
  for x in img protos; do [ -d $b/$x ] && ln -s $b/$x $d/$x; done
  PATHS+=($d); IDS+=($(node -p "require('$b/steerify.json').id"))
done
node -e "console.log(JSON.stringify(process.argv.slice(1)))" $PATHS > $TMP/ws.json

FAIL=0
# Medium text and the usual window; then large text in a wide one (cards grow taller).
for id in $IDS; do for look in "medium 1500" "large 1728"; do
  font=${look% *}; width=${look#* }
  for v in $VIEWS; do
    tab=$v; case $v in search|request) tab=test;; esac
    o=$OUT/$id-$v-$font.json
    defaults delete $SUITE >/dev/null 2>&1 || true
    defaults write $SUITE fontPreset $font
    $BIN --background --dry-sessions --project $id --window-width $width --tab $tab --views-check $o $v >/dev/null 2>&1 & p=$!
    for i in {1..360}; do kill -0 $p 2>/dev/null || break; sleep 0.5; done     # 3 minutes at most
    late=0; kill -0 $p 2>/dev/null && { late=1; kill -9 $p; }
    wait $p 2>/dev/null || true
    line=$(node -e "
      const fs=require('fs');let r=null;try{r=JSON.parse(fs.readFileSync('$o'))}catch{}
      if(!r) console.log('FAIL '+($late?'did not finish in 3 minutes':'crashed or quit'));
      else if(!r.ok) console.log('FAIL '+(r.stuckIn?'stuck in: '+r.stuckIn+' (see '+r.sample+')':r.error));
      else console.log('ok   '+r.steps.length+' steps · longest wait '+r.worstStallMs+' ms ('+r.worstIn+')')")
    [[ $line == ok* ]] && c=green || { c=red; FAIL=1; }
    print -P "  ${(r:12:)id} ${(r:8:)v} ${(r:8:)font} %F{$c}${line//\%/%%}%f"
  done
done; done
[ $FAIL = 1 ] && { print -P "%F{red}✗%f Views check failed"; exit 1; }
print -P "%F{green}✓%f Views check passed"
