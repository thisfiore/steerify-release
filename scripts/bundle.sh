#!/bin/zsh
# Builds Steerify.app (release) into ./build.
#   scripts/bundle.sh            app only, ad-hoc signed: test builds never touch the keychain (no codesign prompt)
#   scripts/bundle.sh --open     same, then open it
#   scripts/bundle.sh --sign     app signed with Developer ID (if the cert is in the keychain)
#   scripts/bundle.sh --dmg      Developer ID app + build/Steerify-<version>.dmg (notarized + stapled)
# Developer ID asks for the key's password on every codesign unless the key lets codesign in:
#   scripts/keychain-allow-codesign.sh   (once, with your login password)
# Version: VERSION file (e.g. 0.5.0). Build number: commits on HEAD.
# Signing: STEERIFY_SIGN_ID overrides the auto-detected "Developer ID Application" identity.
# Notarizing: keychain profile $NOTARY_PROFILE (default "steerify"), made once with
#   xcrun notarytool store-credentials steerify --apple-id <id> --team-id <team> --password <app-specific password>
set -e
cd "$(dirname "$0")/.."
OPEN=0; DMG=0; SIGN=0
for a in "$@"; do case $a in --open) OPEN=1;; --dmg) DMG=1; SIGN=1;; --sign) SIGN=1;; esac; done
[ -n "$STEERIFY_SIGN_ID" ] && SIGN=1

VERSION=$(tr -d ' \n' < VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
SIGN_ID=""
[ $SIGN = 1 ] && SIGN_ID=${STEERIFY_SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}
PROFILE=${NOTARY_PROFILE:-steerify}
# Updates: the appcast is an asset of the public repo's latest release (written by release.sh).
# The private half of this key is in the login keychain (generate_keys --account steerify); back it up.
FEED_URL=${STEERIFY_FEED_URL:-https://github.com/thisfiore/steerify-release/releases/latest/download/appcast.xml}
SPARKLE_PUBLIC_KEY=EU+btwrNxFG3oDaH2s+owVBTN4GXeMtwyDEoodK+3YU=

# The Command Line Tools have no SwiftUI macro plugin (@State fails: "plugin for module SwiftUIMacros not found"), so
# on a Mac where xcode-select points at them (mac-mini, 26 Dec) build with Xcode when it is installed.
if [ -z "$DEVELOPER_DIR" ] && [[ "$(xcode-select -p 2>/dev/null)" == */CommandLineTools ]] && [ -d /Applications/Xcode.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build -c release
# Two identities, so macOS never confuses the app you run with a release (macOS 26 Menu Bar settings keep one record
# per identity; a release re-signing your working copy left the wheel stuck off, 23 Nov):
# One name per kind (Menu Bar settings list apps by their .app FILE name, so two kinds with one name share a row and
# the wheel dies with it, 8 Dec):
#   your Dev build → com.frenkfiore.steerify.dev2, "Steerify Dev.app" in build/ (the app you run, ⌥⌘R);
#                    build/Steerify.app stays as a link to it, for the scripts and the sessions' MCP
#   test builds    → com.frenkfiore.steerify.test, "Steerify Test.app" (STEERIFY_APP_OUT, e.g. build/test/)
#   releases       → com.frenkfiore.steerify, plain "Steerify.app" in build/release/ (the DMG, the feed)
if [ $SIGN = 1 ]; then BUNDLE_ID=com.frenkfiore.steerify; APP_NAME=Steerify; APP_DEFAULT=build/release/Steerify.app
else BUNDLE_ID=com.frenkfiore.steerify.dev2; APP_NAME="Steerify Dev"; APP_DEFAULT="build/Steerify Dev.app"; fi
APP=${STEERIFY_APP_OUT:-$APP_DEFAULT}   # STEERIFY_APP_OUT=build/test: a test build that never replaces the app you run
if [ -n "${STEERIFY_APP_OUT:-}" ] && [ $SIGN = 0 ]; then
  BUNDLE_ID=com.frenkfiore.steerify.test; APP_NAME="Steerify Test"
  # Never "Steerify.app" / "Steerify Dev.app" for a test build: a folder, or any of those names, becomes Steerify Test.app.
  case "${APP:t}" in *.app) [[ "${APP:t}" == "Steerify.app" || "${APP:t}" == "Steerify Dev.app" ]] && APP="${APP:h}/Steerify Test.app";;
                      *) APP="$APP/Steerify Test.app";; esac
fi
mkdir -p "${APP:h}"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SteerApp "$APP/Contents/MacOS/Steerify"
# Sparkle (in-app updates): the framework goes in Contents/Frameworks, found through this rpath.
mkdir -p "$APP/Contents/Frameworks"
# Apple Silicon only: Sparkle ships universal, so keep just its arm64 slice (an Intel slice makes macOS 26
# warn "Support Ending for Intel-Based Apps").
ditto --arch arm64 .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"
# macOS 27's ditto keeps every slice (seen on mac-mini, 26 Dec): thin what is still universal with lipo.
find "$APP/Contents/Frameworks/Sparkle.framework" -type f -perm +111 | while read -r f; do
  lipo -archs "$f" 2>/dev/null | grep -q x86_64 && lipo "$f" -thin arm64 -output "$f.arm64" && chmod +x "$f.arm64" && mv "$f.arm64" "$f"; true
done
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Steerify" 2>/dev/null || true
if [ ! -f build/AppIcon.icns ]; then
  swift scripts/make-icon.swift build/AppIcon.iconset >/dev/null
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/skills" && cp -R skills/steerify "$APP/Contents/Resources/skills/"
# The pixel font for labels (Silkscreen, SIL OFL 1.1: the licence travels with it).
mkdir -p "$APP/Contents/Resources/fonts" && cp fonts/Silkscreen-*.ttf fonts/Silkscreen-OFL.txt "$APP/Contents/Resources/fonts/"
# Frenk's pixel face for the guide after setup (Onboarding.swift).
mkdir -p "$APP/Contents/Resources/guide" && cp art/guide/*.png "$APP/Contents/Resources/guide/"
# The demo project (Tiny Todo, frozen by scripts/demo-freeze.mjs): "Try the demo project" copies it out.
[ -d demo/tiny-todo ] && mkdir -p "$APP/Contents/Resources/demo" && cp -R demo/tiny-todo "$APP/Contents/Resources/demo/"
# What's new (the version badge's panel): this version's notes, when release.sh wrote them before bundling.
# "What's new": the Mac app's own notes (release.sh writes both; older builds only had the full notes).
if [ -f build/app-notes-$VERSION.md ]; then cp build/app-notes-$VERSION.md "$APP/Contents/Resources/whats-new.md"
elif [ -f build/release-notes-$VERSION.md ]; then cp build/release-notes-$VERSION.md "$APP/Contents/Resources/whats-new.md"
else
  # Dev build (no release.sh): the published notes of this version, its "In the app" part, cached per version.
  DEVNOTES=build/dev-notes-$VERSION.md
  if [ ! -s $DEVNOTES ] && command -v gh >/dev/null; then
    gh release view "v$VERSION" -R thisfiore/steerify-release --json body -q .body 2>/dev/null \
      | awk '/^### /{keep=($0=="### In the app")} keep||!/^### /&&!seen{print} /^### /{seen=1}' > $DEVNOTES || true
  fi
  [ -s $DEVNOTES ] && cp $DEVNOTES "$APP/Contents/Resources/whats-new.md"
fi
# The version badge's panel also shows the last 3 versions with app changes, from CHANGELOG.md (newest first).
[ -f CHANGELOG.md ] && awk 'done{next}
  /^## [0-9]/{ if (cnt>0) { printf "%s", buf; if (++n==3) { done=1; next } } buf=$0"\n"; cnt=0; app=0; next }
  /^### /{ app=($0=="### In the app"); next }
  app && /^- \*\*/{ buf=buf $0"\n"; cnt++ }
  END{ if (!done && cnt>0) printf "%s", buf }' CHANGELOG.md > "$APP/Contents/Resources/whats-new-recent.md"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Steerify</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>$BUNDLE_ID</string><key>CFBundleURLSchemes</key><array><string>steerify</string></array></dict></array>
  <key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>Folder</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>Alternate</string><key>LSItemContentTypes</key><array><string>public.folder</string></array></dict></array>
  <key>SUFeedURL</key><string>$FEED_URL</string>
  <key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUScheduledCheckInterval</key><integer>14400</integer>
  <key>NSLocalNetworkUsageDescription</key><string>Steerify finds and talks to your Test Mac on this network.</string>
  <key>NSAppleEventsUsageDescription</key><string>Claude types and clicks in the apps it tests.</string>
  <key>NSBonjourServices</key><array><string>_steerify-pair._tcp</string><string>_steerify-test._tcp</string></array>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST

# Guard: no Intel code anywhere in the bundle (macOS 26 flags any x86_64 slice).
INTEL=$(find "$APP" -type f -perm +111 -exec sh -c 'lipo -archs "$1" 2>/dev/null | grep -q x86_64 && echo "$1"' _ {} \;)
[ -n "$INTEL" ] && { echo "Intel code in the bundle:\n$INTEL" >&2; exit 1; }

if [ -n "$SIGN_ID" ]; then
  # Hardened runtime + secure timestamp: required for notarization. Sparkle's parts first, inside out.
  SPK="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  for part in "$SPK/XPCServices/Installer.xpc" "$SPK/XPCServices/Downloader.xpc" "$SPK/Autoupdate" "$SPK/Updater.app" "$APP/Contents/Frameworks/Sparkle.framework"; do
    codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$SIGN_ID" "$part"
  done
  # Automation, for the Allow button on the Test Mac's checklist: a hardened app declares it to send Apple Events itself.
  # (Claude's own osascript was asked about without it: first run on the mac-mini, 23 Dec.)
  codesign --force --options runtime --timestamp --entitlements scripts/steerify.entitlements --sign "$SIGN_ID" "$APP"
  codesign --verify --strict --deep "$APP"
  echo "built $APP $VERSION ($BUILD), signed: $SIGN_ID"
elif DEV_ID=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1) && [ -n "$DEV_ID" ] && [ -z "${STEERIFY_ADHOC:-}" ]; then
  # Local builds signed with your Apple Development cert: one stable team identity on every rebuild, as releases
  # have. Ad-hoc builds got a dimmed row in System Settings › Menu Bar and a hidden wheel (Dec 2026).
  codesign --force --deep --sign "$DEV_ID" "$APP" >/dev/null 2>&1 || { echo "codesign with $DEV_ID failed" >&2; exit 1; }
  echo "built $APP $VERSION ($BUILD), signed for this Mac: $DEV_ID"
else
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1
  # Ad-hoc identity = the binary's hash by default, so macOS 26 sees every rebuild as a new app (Menu Bar ›
  # Allow in the Menu Bar keeps the old one, the wheel stays hidden). Tie it to the bundle id instead.
  codesign --force --sign - -r="designated => identifier \"$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")\"" "$APP" >/dev/null 2>&1
  echo "built $APP $VERSION ($BUILD), ad-hoc signed$([ $SIGN = 1 ] && echo ' (no Developer ID Application cert in the keychain)' || echo ' (test build; --sign or --dmg for Developer ID)')"
fi

if [ $DMG = 1 ]; then
  OUT=build/Steerify-$VERSION.dmg
  STAGE=build/dmg; rm -rf "$STAGE" "$OUT"; mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "Steerify $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$OUT"
  # macOS registers the staging copy as one more "Steerify" (System Settings › Menu Bar picks the wrong one): forget it.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$STAGE/Steerify.app" 2>/dev/null || true
  rm -rf "$STAGE"
  if [ -n "$SIGN_ID" ]; then
    codesign --force --timestamp --sign "$SIGN_ID" "$OUT"
    if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
      xcrun notarytool submit "$OUT" --keychain-profile "$PROFILE" --wait
      xcrun stapler staple "$OUT"
      spctl -a -t open --context context:primary-signature -v "$OUT"
      echo "notarized $OUT"
    else
      echo "NOT notarized: no notarytool profile '$PROFILE' (see the top of this script)" >&2
    fi
  else
    echo "NOT notarized: needs a Developer ID Application cert" >&2
  fi
  shasum -a 256 "$OUT"
fi

# Your Dev build: build/Steerify.app is a link to it (old paths keep working), and its first build starts from your
# current settings (projects order, tabs, menu bar…): the previous Dev id's, else the release's, once.
if [ $SIGN = 0 ] && [ -z "${STEERIFY_APP_OUT:-}" ]; then
  [ -L build/Steerify.app ] || rm -rf build/Steerify.app
  ln -sfn "Steerify Dev.app" build/Steerify.app
  if [ ! -f ~/Library/Preferences/$BUNDLE_ID.plist ]; then
    for FROM in com.frenkfiore.steerify.dev com.frenkfiore.steerify; do
      [ -f ~/Library/Preferences/$FROM.plist ] || continue
      defaults export $FROM - | defaults import $BUNDLE_ID - && echo "settings copied from $FROM to $BUNDLE_ID"
      defaults write $BUNDLE_ID "NSStatusItem VisibleCC Item-0" -bool true
      break
    done
  fi
fi
[ $OPEN = 1 ] && open "$APP"
true
