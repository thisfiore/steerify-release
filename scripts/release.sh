#!/bin/zsh
# One release, the same every time: this is steer-app's "deploy" in steerify.json, so the Release tab's
# Deploy button and Claude's /steerify ship both run it.
#   scripts/release.sh             release
#   scripts/release.sh --dry-run   everything local (version, DMG, notes, public copy), nothing pushed or published
# Runs in its own clean worktree (../steer-app-release) on the committed main, so sessions' uncommitted edits here never block or leak into a release.
# Steps: checks → performance check (scripts/perf-check.sh) → views check (scripts/views-check.sh) → version (bumps the patch if this one is already released)
#        → notes (bundled as "What's new") + changelogs (steerify.dev/releases.html, CHANGELOG.md; scripts/changelog.mjs)
#        → push private main (site deploys) → DMG (notarized when the Developer ID cert + notary profile exist) + appcast.xml (Sparkle in-app updates)
#        → public repo sync → GitHub Release with the DMG on the public repo → tag v<version> in both repos.
set -e
cd "$(dirname "$0")/.."
PUBLIC_SLUG=${STEERIFY_PUBLIC_SLUG:-thisfiore/steerify-release}
DRY=0; [ "$1" = "--dry-run" ] && DRY=1
say() { print -P "%F{yellow}▸%f $*"; }
die() { print -P "%F{red}✗%f $*" >&2; exit 1; }

# 0. A clean copy. Sessions work on main in this checkout (flow "main") and leave edits in progress here: they must
#    neither stop a release nor slip into it. So the release runs in its own worktree (../steer-app-release, kept
#    between releases for the build cache), on the committed main: what sessions committed ships, the rest waits.
if [ -z "$STEERIFY_RELEASE_MAIN" ]; then
  [ "$(git rev-parse --abbrev-ref HEAD)" = main ] || die "not on main"
  MAIN=$PWD WT=${STEERIFY_RELEASE_WT:-$PWD/../steer-app-release}
  LEFT=$(git status --porcelain --untracked-files=no -- . ':!.steerify')
  [ -n "$LEFT" ] && say "not in this release (uncommitted, other sessions' work in progress):\n$LEFT"
  if [ -d "$WT/.git" ] || [ -f "$WT/.git" ]; then git -C "$WT" checkout -q --detach --force main && git -C "$WT" clean -fdq
  else git worktree add -q --detach "$WT" main || die "could not make the release worktree $WT"; fi
  say "releasing from $WT ($(git -C "$WT" rev-parse --short HEAD))"
  STEERIFY_RELEASE_MAIN=$MAIN STEERIFY_RELEASE_BOARD=$MAIN/.steerify "$WT/scripts/release.sh" "$@" || exit $?
  # Bring this checkout up to the release commits (VERSION, changelog); never touches files sessions are editing.
  git pull -q --ff-only origin main 2>/dev/null || say "this checkout is behind origin/main: git pull --rebase when your sessions are done"
  exit 0
fi

# 1. Checks: the DMG must be exactly a pushed commit of main.
command -v gh >/dev/null || die "gh not installed (brew install gh)"
gh auth status >/dev/null 2>&1 || die "gh not logged in (gh auth login)"
DIRTY=$(git status --porcelain --untracked-files=no -- . ':!.steerify')
[ -z "$DIRTY" ] || die "the release copy is not clean:\n$DIRTY"
git fetch -q origin main && git rebase -q origin/main || die "main does not rebase on origin/main: resolve it in $STEERIFY_RELEASE_MAIN first"

# 1a. Where the checks run: the test plan (steerify.json → testPlan) puts speed and views on the Test Mac (mac-mini).
#     They run there BEFORE this script: the Ship button sends them, or the shipping session with test_on_mac part speed /
#     views; this script is then started with STEERIFY_CHECKED=speed,views and does not run them again. A check the plan
#     puts on the Test Mac never runs on this Mac by itself: the release stops and says how to send it. Only
#     STEERIFY_CHECKS_HERE=1 (the user asked for it) runs it here, in the background.
ONMINI=$(node -e '
  const j=require(process.argv[1]); const p=(j.testPlan&&j.testPlan.parts)||[];
  console.log(p.filter(x=>x.when==="before-release"&&x.place==="testmac"&&(!x.product||x.product==="mac")).map(x=>x.id).join(" "))' "$PWD/.steerify/steerify.json" 2>/dev/null)
for c in ${=ONMINI}; do
  [[ ",$STEERIFY_CHECKED," == *",$c,"* ]] && { say "%F{green}✓%f $c check passed on the Test Mac"; case $c in speed) STEERIFY_SKIP_PERF=1; MINI_PERF=1;; views) STEERIFY_SKIP_VIEWS=1; MINI_VIEWS=1;; esac; continue; }
  [ "$STEERIFY_CHECKS_HERE" = 1 ] && { say "%F{yellow}▸%f $c check runs on this Mac (STEERIFY_CHECKS_HERE=1)"; continue; }
  case $c in speed|views) ;; *) continue;; esac
  die "the $c check runs on the Test Mac, not here. Send it first (Ship button in Steerify, or test_on_mac part $c from the session),\n  then run: STEERIFY_CHECKED=${ONMINI// /,} scripts/release.sh   (STEERIFY_CHECKS_HERE=1 only if the user asks to run it on this Mac)"
done

# 1b. Performance check: the key areas (scroll each tab, switch project) against scripts/perf-budgets.json.
#     A release never makes the app slower. STEERIFY_SKIP_PERF=1 skips it (say why in the release notes).
if [ "$MINI_PERF" = 1 ]; then :
elif [ "$STEERIFY_SKIP_PERF" = 1 ]; then say "%F{red}performance check SKIPPED (STEERIFY_SKIP_PERF=1)%f"
else PERF=0; scripts/perf-check.sh || PERF=$?
  # Keep the result in the board's history (main checkout), pass or fail, and the release copy clean.
  tail -1 .steerify/perf.jsonl >> "$STEERIFY_RELEASE_MAIN/.steerify/perf.jsonl"; git checkout -q -- .steerify/perf.jsonl
  [ $PERF = 0 ] || die "performance check failed (see above: slower than its budget, or the Mac was too busy to time it)"; fi

# 1c. Views check: every main view opened and used (scroll, search, jumps, filters); a stuck or crashed view stops the release.
#     STEERIFY_SKIP_VIEWS=1 skips it (say why in the release notes).
if [ "$MINI_VIEWS" = 1 ]; then :
elif [ "$STEERIFY_SKIP_VIEWS" = 1 ]; then say "%F{red}views check SKIPPED (STEERIFY_SKIP_VIEWS=1)%f"
else
  # Every view, in four parts side by side (own settings and folder each): one after the other took ~20 min, long enough
  # for another session to push a Mac app change and send the release back to the start.
  [ "$STEERIFY_SKIP_PERF" = 1 ] && { STEERIFY_APP_OUT=build/test scripts/bundle.sh >/dev/null || die "the test build failed"; }   # else perf-check just built it
  mkdir -p build; PARTS=("ready test" "choice road" "task release" "search request"); PIDS=()
  for i in {1..4}; do
    STEERIFY_VIEWS_BIN="$PWD/build/test/Steerify Test.app/Contents/MacOS/Steerify" STEERIFY_VIEWS_TAG=part$i scripts/views-check.sh --no-build ${=PARTS[$i]} > build/views-part$i.log 2>&1 & PIDS+=($!)
  done
  BADV=0; for p in $PIDS; do wait $p || BADV=1; done
  cat build/views-part{1..4}.log
  [ $BADV = 0 ] || die "views check failed: a view gets stuck or crashes; fix it before releasing"
fi

# 2. Version: VERSION, bumped once if that release already exists.
VERSION=$(tr -d ' \n' < VERSION)
if gh release view "v$VERSION" -R $PUBLIC_SLUG >/dev/null 2>&1; then
  VERSION=$(echo $VERSION | awk -F. '{print $1"."$2"."$3+1}')
  echo $VERSION > VERSION
  [ $DRY = 1 ] && say "would bump to $VERSION" || { git add VERSION; git commit -q -m "Release $VERSION"; }
fi
say "Steerify $VERSION"
PREV=$(gh release list -R $PUBLIC_SLUG --limit 1 --json publishedAt -q '.[0].publishedAt' 2>/dev/null)
SINCE=${PREV:-2026-11-18}   # first release: everything approved since the v0.5 notes

# 3. Notes from the board, before the build (the app bundles them for its "What's new" panel), and the
#    changelogs from the same notes: steerify.dev/releases.html + CHANGELOG.md (public repo), committed here.
mkdir -p build
NOTES=build/release-notes-$VERSION.md
node scripts/release-notes.mjs $VERSION $SINCE > $NOTES
APPNOTES=build/app-notes-$VERSION.md   # the Mac app only: its "What's new" and the update panel (appcast)
node scripts/release-notes.mjs $VERSION $SINCE --app > $APPNOTES
if [ $DRY = 1 ]; then node scripts/changelog.mjs $VERSION $NOTES --out build/changelog-preview
else
  node scripts/changelog.mjs $VERSION $NOTES
  git add site/releases.html site/llms.txt site/sitemap.xml CHANGELOG.md
  git diff --cached --quiet || git commit -q -m "Changelog $VERSION"
fi

# 3b. Private main pushed (steerify.dev deploys from it, with the new "What's new" entry).
#     The checks take ~20 min and sessions keep pushing meanwhile (iPhone, board syncs): if main moved, the release
#     commits go on top of it, unless what came in changes the Mac app (then the checks no longer cover the build).
if [ $DRY = 0 ]; then
  git fetch -q origin main
  if ! git merge-base --is-ancestor origin/main HEAD; then
    MACAPP=$(git diff --name-only HEAD...origin/main -- Sources Package.swift Package.resolved scripts/bundle.sh skills/steerify fonts art/guide demo/tiny-todo)
    [ -z "$MACAPP" ] || die "main got Mac app changes during the checks ($(echo $MACAPP | tr '\n' ' ')): run the release again"
    say "main moved during the checks (no Mac app changes): release commits go on top"
    git rebase -q origin/main || { git rebase --abort; die "the release commits do not rebase on origin/main"; }
  fi
fi
[ $DRY = 1 ] && say "would push private main" || git push -q origin HEAD:main
SHA=$(git rev-parse --short HEAD)

# 3c. Relay (relay.steerify.dev): shared choices / tests, feedback and HQ only work once it runs their code, and it
#     has its own deploy (relay/deploy.sh, never on push). Relay changes not live yet go out with this release, so a
#     feature never ships on the Mac while the relay still refuses it (request r261210-154711).
RELAY_APP=$(doctl apps list --format ID,Spec.Name --no-header 2>/dev/null | awk '$2=="steerify-relay"{print $1}')
RELAY_LIVE=$([ -n "$RELAY_APP" ] && doctl apps get $RELAY_APP -o json 2>/dev/null | node -e 'try{const a=JSON.parse(require("fs").readFileSync(0))[0];process.stdout.write((a.active_deployment.services||[]).map(s=>s.source_commit_hash).find(Boolean)||"")}catch{}')
if [ -z "$RELAY_LIVE" ] || ! git cat-file -e "$RELAY_LIVE^{commit}" 2>/dev/null; then
  say "relay: can't tell which commit is live (doctl?): check relay/ changes by hand, deploy with relay/deploy.sh"
elif git diff --quiet $RELAY_LIVE HEAD -- relay; then
  say "relay: up to date (${RELAY_LIVE:0:8})"
else
  CHANGED=$(git diff --name-only $RELAY_LIVE HEAD -- relay | tr '\n' ' ')
  if [ $DRY = 1 ]; then say "relay: not live since ${RELAY_LIVE:0:8} ($CHANGED): would deploy it"
  else say "relay: deploying, not live since ${RELAY_LIVE:0:8} ($CHANGED)"; relay/deploy.sh || die "relay deploy failed: fix it, then run the release again"; fi
fi

# 4. DMG.
[ $DRY = 1 ] && [ -n "$(git status --porcelain VERSION)" ] && trap 'git checkout -q VERSION' EXIT
scripts/bundle.sh --dmg
DMG=build/Steerify-$VERSION.dmg
[ -f $DMG ] || die "no $DMG"
# 4c. Appcast for in-app updates (Sparkle): one item, the DMG signed with the EdDSA key in the login keychain.
SPARKLE_BIN=.build/artifacts/sparkle/Sparkle/bin
SIG=$($SPARKLE_BIN/sign_update --account steerify $DMG) || die "sign_update failed: is the Sparkle key in the keychain? (generate_keys --account steerify)"
BUILDNO=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" build/release/Steerify.app/Contents/Info.plist)
# Feature titles, newest first: the app shows them when you hover "Restart to update".
DESC=$(grep '^- \*\*' $APPNOTES | sed -E 's/^- \*\*(.*)\*\*.*/\1/' | tail -r | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's#.*#<li>&</li>#' | tr -d '\n')
cat > build/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Steerify</title>
    <item>
      <title>Steerify $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILDNO</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <description><![CDATA[<ul>$DESC</ul>]]></description>
      <sparkle:releaseNotesLink>https://github.com/$PUBLIC_SLUG/releases/tag/v$VERSION</sparkle:releaseNotesLink>
      <enclosure url="https://github.com/$PUBLIC_SLUG/releases/download/v$VERSION/Steerify-$VERSION.dmg" type="application/octet-stream" $SIG/>
    </item>
  </channel>
</rss>
XML
say "appcast: build $BUILDNO"
if xcrun stapler validate -q $DMG >/dev/null 2>&1; then PRE=(); say "notarized"
else PRE=(--prerelease); say "not notarized → pre-release (testers: Privacy & Security → Open Anyway)"; fi

# 5. Notes (written in step 4b). A skipped check says why (STEERIFY_SKIP_REASON), on GitHub only, not in the app.
# Checks that passed on the Test Mac were not skipped: only the ones nobody ran count.
[ "$MINI_PERF" = 1 ] && STEERIFY_SKIP_PERF=0; [ "$MINI_VIEWS" = 1 ] && STEERIFY_SKIP_VIEWS=0
if [ "$STEERIFY_SKIP_PERF" = 1 ] || [ "$STEERIFY_SKIP_VIEWS" = 1 ]; then
  SKIPPED=$( { [ "$STEERIFY_SKIP_PERF" = 1 ] && echo -n "speed check"; [ "$STEERIFY_SKIP_PERF$STEERIFY_SKIP_VIEWS" = 11 ] && echo -n " and "; [ "$STEERIFY_SKIP_VIEWS" = 1 ] && echo -n "views check"; true; } )
  printf '\n> Released with the %s skipped%s.\n' "$SKIPPED" "${STEERIFY_SKIP_REASON:+: $STEERIFY_SKIP_REASON}" >> $NOTES
fi
if [ ${#PRE} -gt 0 ]; then
  printf '\n> Not notarized yet: after the first try to open it, go to System Settings → Privacy & Security → Open Anyway.\n' >> $NOTES
fi
say "notes: $NOTES"; sed 's/^/    /' $NOTES

# 6. Public repo + GitHub Release.
if [ $DRY = 1 ]; then
  scripts/publish-public.sh
  say "dry run done: would publish v$VERSION ($SHA) with $(du -h $DMG | cut -f1) DMG on $PUBLIC_SLUG"
  exit 0
fi
scripts/publish-public.sh --push
cp $DMG build/Steerify.dmg   # same file under a fixed name: /releases/latest/download/Steerify.dmg always works
gh release create "v$VERSION" $DMG build/Steerify.dmg build/appcast.xml -R $PUBLIC_SLUG --target main --title "Steerify $VERSION" --notes-file $NOTES $PRE
git tag -f "v$VERSION" && git push -q -f origin "v$VERSION"
say "released: https://github.com/$PUBLIC_SLUG/releases/tag/v$VERSION"
