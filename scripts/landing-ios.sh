#!/bin/zsh
# A real recording of the iPhone app for the landing: the simulator films the app walking itself through
# Ready → a decision deck → To test → a test → Roadmap (-demoTour), on a staged Tiny Todo board with the demo deck.
#   scripts/landing-ios.sh            → build/clips/iphone.mov   (SKIP_BUILD=1: use ios/build as it is)
set -e
ROOT=${0:A:h:h}; APP=com.frenkfiore.steerify.ios
STAGE=$(mktemp -d)/stage
BOARD=$(node $ROOT/scripts/demo-stage.mjs $STAGE 20 tiny-todo)
node $ROOT/scripts/clips/demo-extra.mjs $BOARD deck >/dev/null
cd $ROOT/ios
if [ -z "$SKIP_BUILD" ]; then
  command -v xcodegen >/dev/null && xcodegen generate -q
  xcodebuild -project Steerify.xcodeproj -scheme Steerify -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES build -quiet
fi
DEV=${SIM_DEV:-$(xcrun simctl list devices available | grep -m1 -E "iPhone 18 Pro \(|iPhone 17 Pro \(" | grep -oE '[0-9A-F-]{36}')}
xcrun simctl boot $DEV 2>/dev/null || true
xcrun simctl bootstatus $DEV -b >/dev/null
xcrun simctl status_bar $DEV override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl uninstall $DEV $APP 2>/dev/null || true
xcrun simctl install $DEV build/Build/Products/Debug-iphonesimulator/Steerify.app
OUT=$ROOT/build/clips; mkdir -p $OUT; rm -f $OUT/iphone.mov
TOUR=${TOUR:-"2.5=deck:nonna,7=close,7.6=test,9.6=focus:first-version,13=close,13.6=road,16=ready"}
xcrun simctl io $DEV recordVideo --codec h264 --force $OUT/iphone.mov >/dev/null 2>&1 &
REC=$!
sleep 1.5
xcrun simctl launch $DEV $APP -demoBoard $BOARD -demoLink -demoSessions -demoTour "$TOUR" >/dev/null
sleep ${SECS:-19}
kill -INT $REC; wait $REC 2>/dev/null || true
xcrun simctl terminate $DEV $APP 2>/dev/null || true
S0=${STAGE:h}; rm -rf "${S0:?}"
echo "→ $OUT/iphone.mov"
