<p align="center">
  <img src="site/assets/icons/icon-256.png" width="96" height="96" alt="Steerify">
</p>
<h1 align="center">Steerify</h1>
<p align="center"><b>Steer Claude with 1 click.</b><br>
The easy way to run <a href="https://claude.com/claude-code">Claude Code</a>: a native Mac app for many projects and a dozen sessions.</p>

<p align="center">
  <a href="https://github.com/thisfiore/steerify-release/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/thisfiore/steerify-release?include_prereleases&label=release&color=ffb020"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-f2e8cf"></a>
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-8fb0ff">
  <a href="https://github.com/thisfiore/steerify-release/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/thisfiore/steerify-release?color=4ade80"></a>
</p>

<p align="center">
  <a href="https://github.com/thisfiore/steerify-release/releases"><b>Download for Mac</b></a> ·
  <a href="https://steerify.dev">steerify.dev</a> ·
  <a href="https://github.com/thisfiore/steerify-release/issues/new?template=bug.yml">Report a bug</a> ·
  <a href="https://github.com/thisfiore/steerify-release/issues/new?template=feature.yml">Suggest a feature</a>
</p>

<p align="center"><img src="docs/img/loop.gif" width="820" alt="The real app runs the loop on three projects at once: request, choose, build, refine, test, ship, and again. Every step you own is one click."></p>
<p align="center">Request → choose → build → test → ship, on several projects at once. Every step you own is one click.</p>

## The problem

Nine Claude sessions open. Fine, nineteen. Okay, ninety-nine. Three of them are waiting on you. Guess which.

<p align="center"><img src="docs/img/problem.gif" width="820" alt="A wall of terminals grows from 9 to 99; three of them turn amber"></p>

Steerify puts every session on a roadmap item and shows you the ones that need you.

## Three taps, always the same

Whatever Claude is doing, it asks you the same way. A choice is a picture to pick. Finished work is a picture to look at. Done is one OK.

<table>
  <tr>
    <td width="33%"><img src="site/assets/shots/crops/tap-pick.jpg" alt="A choice: the option as a picture, one button to choose it"><br><b>Pick.</b> Claude asks with pictures, one per option. Pick one, or blend two with a note.</td>
    <td width="33%"><img src="site/assets/shots/crops/tap-look.jpg" alt="A test: the picture, Looks right or To refine"><br><b>Look.</b> Work comes back as pictures. One test, one picture, one line to check. Not right? Refine.</td>
    <td width="33%"><img src="site/assets/shots/crops/tap-ok.jpg" alt="The release: the app is out"><br><b>OK.</b> It goes to the release. The session commits, pushes and deploys.</td>
  </tr>
</table>

## Many sessions, no chaos

A dozen sessions, you only see your turn. Every Claude Code session on every project is a card: who works, what each one touches, who waits on you. The ones that need you come first, in amber.

<p align="center"><img src="docs/img/sessions.gif" width="820" alt="The sessions grid, recorded: seven Claude Code sessions as cards, two waiting on you, four working, one idle"></p>

## Why it stays easy

Claude never builds on a guess. It asks on the board first, one picture per option, and you answer in seconds:
pick one, blend two with a note, write your own, or park it. Your answers start the build.

<p align="center"><img src="docs/img/decide.gif" width="820" alt="A choice with three mockups: pick B, blend in A, add a note, done, build"></p>

<table>
  <tr>
    <td width="50%"><img src="docs/img/build.gif" alt="Roadmap items each start a briefed session"><br><b>Build the right thing.</b> Each answer starts a Claude session, already briefed, in the right repo.</td>
    <td width="50%"><img src="docs/img/sync.gif" alt="Sessions deliver and their items move to To test"><br><b>Always in sync.</b> Every session sits on its roadmap item. The status moves on its own.</td>
  </tr>
  <tr>
    <td><img src="docs/img/filter.gif" alt="Nine sessions filtered down to the three waiting on you"><br><b>Only what needs you.</b> Many sessions running, a few waiting on you. You see those.</td>
    <td><img src="docs/img/standard.gif" alt="Three deliveries checked against the same design and tests"><br><b>One standard.</b> Finished work arrives as pictures, checked against the same design and tests. Pin a note where it is wrong.</td>
  </tr>
</table>

All the ideas behind it, each beside its real screen: [steerify.dev/features.html](https://steerify.dev/features.html).

## The real app

On the demo projects that come with it (Tiny Todo and Nonna Says), on the Mac and the iPhone.

<p align="center"><img src="site/assets/shots/marketing/web/hero.jpg" width="820" alt="Steerify on the Mac and on the iPhone, the same board on both"></p>

<table>
  <tr>
    <td width="50%"><img src="site/assets/shots/marketing/web/decide.jpg" alt="A choice on the Mac and on the iPhone: each option is a picture"></td>
    <td width="50%"><img src="site/assets/shots/marketing/web/test.jpg" alt="A test opened full size, with Looks right, OK, Refine and Broken"></td>
  </tr>
  <tr>
    <td><img src="site/assets/shots/marketing/web/ship.jpg" alt="The Release tab: App v0.5.13 is out"></td>
    <td><img src="site/assets/shots/marketing/web/sessions.jpg" alt="The sessions grid on the Mac, your turn on the iPhone"></td>
  </tr>
  <tr>
    <td><img src="site/assets/shots/marketing/web/mark.jpg" alt="A request: numbered marks on a screenshot and one sentence"></td>
    <td><img src="site/assets/shots/marketing/web/roadmap.jpg" alt="The roadmap: chapters with key results, on the Mac and the iPhone"></td>
  </tr>
  <tr>
    <td><img src="site/assets/shots/marketing/web/phone.jpg" alt="A delivery tested at phone width"></td>
    <td><img src="site/assets/shots/marketing/web/voice.jpg" alt="Two iPhones with a new request said out loud, each sorted as a refinement and filed under a chapter"></td>
  </tr>
</table>

On your iPhone (private beta): review, pick and ask from anywhere. Say a request out loud and Steerify files it.

## Install

1. [Download the latest build](https://github.com/thisfiore/steerify-release/releases), open the DMG and drag Steerify to Applications.
2. Open it and add a project: pick any folder. Steerify creates a `.steerify/` board inside it.
3. Start an item. It opens a Claude Code session in the right repo, already briefed.
4. That's it for updates: Steerify downloads new versions by itself. Click the green **Update** next to the logo, or just quit.
   Click the version badge to see what's new.

Or with Homebrew:

```sh
brew tap thisfiore/steerify https://github.com/thisfiore/steerify-release
brew trust thisfiore/steerify   # Homebrew 7+ asks you to trust third-party taps
brew install --cask steerify
```

You need macOS 15 or later and [Claude Code](https://claude.com/claude-code) with your own login. Mac only.

Early builds are not notarized by Apple yet: the first time, open the app from System Settings → Privacy & Security → Open Anyway.

## Under the hood

- **Native.** SwiftUI and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) terminals. No Electron.
- **Your board lives in your repo.** Plain JSON files in a workspace folder, described in [`docs/FORMAT.md`](docs/FORMAT.md). Delete Steerify and it is all still yours.
- **A Claude Code skill does the talking.** Steerify installs [`skills/steerify`](skills/steerify/SKILL.md), the loop every session follows: read the item, ask choices on the board, deliver to To test, read verdicts, release.
- **Three ways to use git,** per project: on main, a worktree per feature, or a branch with a pull request that your OK merges.
- **A Test Mac, if you have a second one.** Pair it with a code: tests that open windows, screenshots and films run there, on a testing branch that merges every feature in test. `scripts/test-mac-test.sh` checks it with two copies on one Mac.
- **Release by product.** One card per thing you ship (Mac app, website, iPhone app) with its live version. Ship one: it shows shipping, then live.
- **Your dev servers, under the sessions.** Processes from `steerify.json` sit under the session list: start, stop, restart, read the logs.
- **The small jobs stay on your Mac.** Session summaries, request sorting and screenshot checks use Apple Intelligence on-device, when it is turned on. Claude Code still does the building.

<p align="center"><img src="docs/img/flows.gif" width="820" alt="On main, worktree per feature, or branch plus pull request"></p>

## Build from source

```sh
scripts/bundle.sh                         # → build/Steerify Dev.app (build/Steerify.app links to it)
STEERIFY_APP_OUT=build/test scripts/bundle.sh   # → build/test/Steerify Test.app (test builds: own name and id)
scripts/bundle.sh --dmg                   # → build/release/Steerify.app (only releases are plain "Steerify")
open "build/Steerify Dev.app"
```

The landing page ([steerify.dev](https://steerify.dev)) is in `site/`. The pictures in this README come from it: the pixel scenes with `node scripts/readme-art.mjs`, the loop and the sessions grid with `node scripts/readme-clips.mjs`, the framed app pictures with `scripts/marketing-shots.sh` (after `scripts/demo-shots.sh` and `scripts/ios-shots.sh`).

## Feedback

Found a bug or want something? In the app: the **Beta** pill or the Help menu → Report a bug / Ask for a feature (it shows what is sent, and you see it move to fixed). Or [open an issue](https://github.com/thisfiore/steerify-release/issues/new/choose): there is a short form for each. To contribute code, read [CONTRIBUTING.md](CONTRIBUTING.md).

## License and name

Code is [MIT](LICENSE). The Steerify name and logo are not covered by that license — see [TRADEMARK.md](TRADEMARK.md).

Independent project, not affiliated with Anthropic or Apple. Claude is a trademark of Anthropic; Apple Intelligence is a trademark of Apple.
