# Install the Test Mac standard

Goal: this project says what its Test Mac tests, how and when (`steerify.json → testPlan`), and its testing and
release guide says the same. After this, no session works out again how to build and start a part.

Work in this order. Check what is already there first; never do a step twice. Already installed ("Check with
Claude") → compare the plan with the code, fix what is out of date, run step 5 for the parts that changed.

## 1. Parts
A part = something a person would test on its own, or a check that runs by itself. Read `products`, `processes`,
`environments` and `release` in `steerify.json`, the README, the scripts, the CI. 2–6 parts, never more than 12:

| It is | Part | place | when |
| --- | --- | --- | --- |
| An app with windows (Mac, simulator, emulator) | the app | `testmac` | `feature` |
| A web app people click through, with a login or real data | the local web | `testmac` | `feature` |
| A static page an invisible browser can test | the site | `here` | `feature` |
| Speed, every view, a long suite | the check | `testmac` | `before-release` |
| An app people install or that updates itself | install, update | `testmac` | `release` |
| Unit tests, linters, builds | no part: every session runs them where it is | | |

Examples: a Mac app → the app (feature) + speed (before-release) + install and update (release). A platform with a
phone app → the iOS app + the local web. An API alone → usually nothing: say so and stop.

## 2. Run it clean
Per part, `how` = the exact commands that build and start it on a Mac that has only the repo. Try them in a fresh
clone in a temporary folder, never in the user's checkout. Write down what a clean Mac lacks as `needs`: tools
(Xcode, node, a simulator), files git ignores (`.env`), a test login, another repo or a database that must run too.
- Name a secret, never write it: the plan is in git. The user puts it once in the project's folder on the Test Mac.
- **Test data only.** A part that would write to production, send mail or charge someone is not ready: point it at a
  local or test backend first. No way to do that → ask with a choice, leave the part out until answered.
- A check with limits measured on this Mac (speed) needs its own limits on the Test Mac: a separate file, set from
  3 runs there + a margin. Never compare one Mac's numbers with the other's limits.

## 3. Plan
`set_test_plan {parts: [...]}` (Steerify MCP), the whole plan in one call. `name` as the user says it, `what` ≤ 60
characters, `steps` 2–8, each with what should be seen. `before-release` and `release` parts always have steps.
`release` parts test the released copy, not the code: install it on a clean Mac and open it; install the version
before and let it update itself; its data and settings are still there.
Several `products` in `steerify.json` → each `before-release` and `release` part names its `product`.

**The release runs them.** Pressing Ship in Steerify sends the product's `before-release` parts to the Test Mac first and
ships only when they pass; once it is live, the `release` parts go there by themselves. The release script gets
`STEERIFY_CHECKED=<part ids, comma separated>` for what just passed: make it skip only the same check, and keep
running it when the variable is empty (Test Mac off, a release from a terminal).

## 4. Guide
Where the project keeps its rules (`CLAUDE.md`, else the README; none → the README), one short section "Testing":
the parts, "send them with `test_on_mac` and `part`", what runs before a release, what never to touch (production
data). `release.notes` in `steerify.json` (`set_release_config`, keep all that is there): one line, which parts run before a release and
which test the released copy. Old instructions that say otherwise → change them, don't leave both.

## 5. Prove it
Send one short test per `testmac` part with `test_on_mac {title, part}`. It passes, or the plan is wrong: fix `how`
or `needs` and send it again. Missing on the Test Mac → its waiting screen shows it; list it for the user.
No Test Mac connected → finish anyway, and say in `issues[]` that no part was proven there.

## Finish
One To test card, `kind: "local"`: a picture from the Test Mac per part, `tested[]` with what really ran there,
`issues[]` with what is missing. Then `update_request` (status done, one line).
