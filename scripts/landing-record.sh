#!/bin/zsh
# Real recordings of the app for the landing clips: the frozen demo (Tiny Todo) in a test copy, the window off screen,
# scripted with the app's test hooks (--click, --keys, --type-note…) while --record films it.
#   scripts/landing-record.sh <name> <seconds> <app arguments…>     → build/clips/<name>/f*.jpg + frames.txt
#   NO_BUILD=1 to use the app as built. Your projects, sessions and settings are untouched.
set -e
cd "$(dirname "$0")/.."
name=$1; secs=$2; shift 2
[ -n "$NO_BUILD" ] || scripts/bundle.sh >/dev/null
APP=$(ls -d build/Steerify*.app | head -1); BIN="$APP/Contents/MacOS/$(defaults read "$PWD/$APP/Contents/Info" CFBundleExecutable)"
DEMO=${DEMO:-tiny-todo}
TMP=$(mktemp -d)
BOARD=$(node scripts/demo-stage.mjs $TMP/$DEMO 20 $DEMO)
[ -n "$EXTRA" ] && node scripts/clips/demo-extra.mjs $BOARD ${=EXTRA}
echo "[\"$BOARD\"]" > $TMP/workspaces.json
mkdir -p $TMP/shots && i=0
for f in demo/$DEMO/.steerify/img/*/*.png; do i=$((i+1)); cp $f "$TMP/shots/Screenshot 2026-11-20 at 10.4$i.00.png"; done
export STEERIFY_SHOTS_DIR=$TMP/shots
git -C ${BOARD:h} init -q && git -C ${BOARD:h} -c user.name=demo -c user.email=demo@example.com commit -qam demo --allow-empty >/dev/null 2>&1
mkdir -p $TMP/home
export STEERIFY_PREFS_SUITE=com.frenkfiore.steerify.democlips
defaults delete $STEERIFY_PREFS_SUITE >/dev/null 2>&1 || true
defaults write $STEERIFY_PREFS_SUITE onbStep -string done
defaults write $STEERIFY_PREFS_SUITE onbSeen -array choice test gallery
defaults write $STEERIFY_PREFS_SUITE sessionLayout -string ${LAYOUT:-list}
[ -n "$TERMFRAC" ] && defaults write $STEERIFY_PREFS_SUITE terminalFraction -float $TERMFRAC
OUT=$PWD/build/clips/$name; rm -rf "${OUT:?}"; mkdir -p $OUT
HOME=$TMP/home STEERIFY_WORKSPACES=$TMP/workspaces.json "$BIN" --background --project $DEMO "$@" --record $OUT $secs ${FPS:-30} ${START:-3} >/dev/null 2>$OUT/log.txt || true
grep -h "record:" $OUT/log.txt | tail -1
rm -rf "${TMP:?}"
