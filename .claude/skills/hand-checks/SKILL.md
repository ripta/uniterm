---
name: hand-checks
description: Regenerate the hand-check bundle. Find every check the reports and proposals left to the user that has no record of being done. Automate what a test can prove, turn looks into UI-test screenshots for a person to review, and write step-by-step guides, fixtures, and helper scripts only for what needs real hardware or VoiceOver. Builds an offline HTML runner that testers use to record verdicts. Also ingests results files that testers send back. Triggers: "regenerate the hand checks", "build the hand-check bundle", "what hand checks are outstanding", "ingest these hand-check results".
---

# Hand checks

A hand check is a check no automated test can make. A person uses real hardware, VoiceOver, a Keychain prompt, Finder
or Spotlight, or judges the feel of a gesture. The bundle provides everything the check runs against. A tester never
brings a website or an account. Runs and reports leave checks "to the user", and nothing
else tracks them. This skill finds the open ones and sorts them three ways:

- What a test can prove, a UI test or a package test proves. It never reaches a tester.
- A look that needs no special hardware becomes a screenshot review. A UI test drives the state and keeps the
  screenshots. A person judges them in the runner with a thumbs up or down and a comment, and never repeats the steps.
  The agent builds the mechanics and makes no judgment of the look.
- What is left is a hand check, with a guide, fixtures, and helper scripts.

The bundle that testers unzip and run holds the reviews and the hand checks.

The bundle is generated output. It is never committed. This skill and its `assets/` are the only committed parts.

## Output

Write the bundle to `~/tmp_work/uniterm-hand-checks-<YYYYMMDD>/` unless the user names another place. That folder is
outside the sandbox's write list, so build in the scratchpad and copy it there with one unsandboxed command at the
end. If a bundle from an earlier run exists, ask whether to reuse its checks before starting (see step 3).

Never overwrite an existing bundle unless the user asks for that. When the folder already exists, add the first free
suffix, such as `-2`. Do the same when the user names a folder that exists. Naming a folder is not asking to overwrite
it. Reusing an earlier bundle's checks reads that bundle and never changes it.

When the user does ask to overwrite a bundle, replace its files in place and leave its `stamp.js` alone. That file
records the testers' launches.

The bundle layout, the `check.json` format, the launch modes, and the fixture rules are in `assets/CONTRACT.md`. Read
it first. Every writer follows it.

## 1. Harvest candidates

Read the sources. Do not rely on a fixed list from an earlier run.

- `spec/reports/*.md`: sections and lines saying "left to the user", "left for the user", "checks left to the user",
  "for the user", "left open", "visual check", "hand check", "hands-on", "by hand", "untested", "unverified", "real
  hardware".
- `spec/proposals/*.md` As built blocks: "Left to the user", "the user checks", "the user's eyes", and milestones
  titled "The user's check". A report and its proposal often disagree in detail. The proposal's As built is usually
  more complete.
- Extract whole sections, not grep lines. A grep cut at 200 characters hides the sentence that says a check was done.
  An awk pass that prints each matching heading through the next heading of the same level works well.

Leave out "left for the user" items that are decisions, such as ADR candidates, freeze hunks, or wording choices.
They are not hand checks.

## 2. Sort each candidate

Look for evidence before calling anything outstanding:

- The proposal's Decision Log: entries such as "the user ran the visual check", "the user's choice in a hands-on
  review", "the user confirmed".
- A report's "The user's hand check", "Hands-on review", or "the user's checks" section.
- `spec/proposals/history.md`.
- `git log -i --format='%ad %s' --date=short -E --grep='visual check|hand check|hands-on|user.s check'`.
- A later proposal that superseded the behavior, from "Superseded in part" markers and the index.

Each candidate lands in one bucket:

- **no-record**: nothing says it was done. Say "no record", never "not done".
- **partial**: a review covered part of it. The check's notes say what was covered and when.
- **done**: cite the evidence, and drop it.
- **obsolete**: the behavior is gone. Cite the change, and drop it.
- **scheduled**: its milestone is NOT STARTED. Leave it to that milestone.

Sort each outstanding candidate once more, by what it needs:

- **automate**: its result is state a test can read: files, processes, exit statuses, accessibility values, pane
  counts, focus, menu titles, dialog text. Write the test. It is not a hand check.
- **review**: it judges a look and needs no special hardware. Write the UI test that keeps its screenshots, and a
  `"kind": "review"` entry per the contract.
- **hand**: it needs what no test reaches. Keep it as short as the need allows.
- **drop**: it checks a dependency's own behavior, such as WebKit or MapKit, and not what uniterm does with it.

Show the user the buckets in chat before writing guides, then go on without waiting unless something needs a
decision.

## 3. Reuse an earlier bundle

When an earlier bundle exists, its `checks/*/check.json` files are a head start. For each still-outstanding candidate
with a matching check, give the writer that file to re-verify against current code instead of writing from scratch.
Drop checks whose candidate is now done or obsolete. A results file the testers sent back is evidence too. Ingest it
first, per "Ingesting results".

## 4. Write the checks

Split the candidates into at most 6 groups along proposal lines, and start one `general-purpose` agent per group in
parallel. Give each the brief in `assets/BRIEF.md`, filled in with its candidates and their sources by file and line.

While they run, copy `assets/index.html`, `assets/launch.sh` (to `scripts/launch.sh`), `assets/build.py` (to
`tools/build.py`), `assets/collect-reviews.py` (to `tools/collect-reviews.py`), `assets/README.md`, and
`assets/CONTRACT.md` into the bundle. Make the scripts executable.

The **automate** and **review** candidates are code, not bundle content. Write their tests in the repo, run them with
`make test-app-select`, and commit them like any other test. Then run `tools/collect-reviews.py --repo <checkout>` in
the bundle, without the sandbox, to copy the review screenshots in.

## 5. Verify the writers' work

Writers read code but never run the app, so their reports carry claims to check:

- Every bug a writer reports: check it against the code before filing. File confirmed ones in `spec/bugs/` per the
  project's bug format, add an index row, and commit each in its own commit. A claimed bug can be intended behavior,
  so read the code's own docs first.
- Helper scripts that reach the app's socket: the listener is `<script folder>/<pid>.sock`. `launch.sh` exports
  `UHC_SOCKET_DIR` and writes the pid to `$UHC_STATE/app.pid`.
- Anything a writer could not confirm in code stays hedged in the check's notes, so testers record what they see.
- Grep the bundle's fixtures and scripts for personal paths and names before copying it out.
- Review screenshots may show the user's account name, machine name, and home paths. That is fine. Never flag it,
  ask about it, or change the tests to hide it. Screenshots stay in the bundle and are never committed.

## 6. Build and test

1. `python3 tools/build.py` in the bundle. It validates every check and writes `checks.js`, each `GUIDE.md`, and
   `CHECKS.md`. Fix every problem it lists.
2. Test the runner in headless Chrome with `assets/harness.js`. Copy `index.html` to `_test.html` with
   `<script src="../harness.js"></script>` before `</body>`, put `harness.js` beside the bundle, and run Chrome with
   `--headless=new --user-data-dir=<temp> --allow-file-access-from-files --virtual-time-budget=4000 --dump-dom`. The
   harness prints its results into `#harness-out`. Chrome needs the sandbox off. Take `--screenshot` captures in
   light and with `--force-dark-mode`, and look at them. Delete `_test.html` and any test `stamp.js` afterwards.
3. Copy the bundle out with one unsandboxed `mkdir <new folder> && cp -R <bundle>/. <new folder>/`. Leave `-p` off the
   `mkdir`, so it fails when the folder exists. Then pick the next suffix.

## 7. Report

Tell the user:
- the bundle path and check count by proposal
- what changed from the harvest: new, carried over, done, obsolete
- bugs filed, by file name, and claimed bugs that proved to be intended
- what no one has run yet, such as helper scripts never run against the real app
- when an earlier bundle exists, how testers carry their saved results over: pick all proposals in the old bundle's
  page, press **Export results**, then use **Import results** in the new one

## Ingesting results

Testers send `results-<name>-<scope>-<date>.json` files, in the format `uniterm-hand-check-results`. For each result:

- **Pass**: add an As built line to the proposal's milestone, such as "On <date> <tester> ran the hand check <id> on
  <commit>, and it passed." Use the stamp's commit and the result's date.
- **Pass with changes**: the note is UI feedback. Build it as polish under the project's UI Feedback rule.
- **Fail**: reproduce it, then fix it or file it in `spec/bugs/`.
- **Couldn't run**: the check stays outstanding. Note what blocked it.
- **Looks good**, on a screenshot review: add an As built line, such as "On <date> <tester> reviewed the screenshots of
  <id>, taken on <commit>, and they look right."
- **Needs changes**, on a screenshot review: the comment is UI feedback. Build it as polish, then rerun the test and
  collect the screenshots again for another review.

As built lines name a commit by its subject, never by its SHA.

Commit the proposal edits by path. Never commit the results file or the bundle.

## Pitfalls seen before

- Only a Debug build honors the `UNITERM_` isolation variables. `launch.sh` always builds Debug.
- `launch.sh` runs every check from its own copy at `.build/hand-checks/_app/uniterm.app`. A helper or step that
  names `.build/DerivedData/...` points at whatever the last `make build` made, not the app under test.
- Testers' ticks are stored by each expected item's place in its check. Regenerating a bundle must keep the order
  and wording of a carried-over check's `expected` items, or saved ticks land on the wrong items.
- Some browsers keep a file page's saved results per path, so a bundle at a new path can start empty there. Testers
  carry their results over with an export and an import. That is no reason to overwrite the old bundle.
- uniterm scrubs `UNITERM_` and `GHOSTTY_` variables from what its shells inherit. Helpers use the `UHC_` names.
- Never start the app with `&` from a script. A background job starts with SIGINT ignored, and the app's terminals
  inherit it, so Ctrl-C stops working.
- The browser's website data store is the real one unless a check passes `--env UNITERM_BROWSER_STORE=memory`.
- `launch: real` checks are for Finder, Dock, and Spotlight launches. Launch Services picks whichever uniterm.app it
  registered, so other copies must be quit.
- A check that asked a tester to crash the app three times inside its restore window could not be run by hand. Nor
  could checks that read file and process state across three terminal tabs. A hand check covers only what needs a
  person. Timed parts go in a helper script, and state results go in automated tests. See the rules in
  `assets/BRIEF.md`.
- Writers sometimes tune a check to current code where the proposal says otherwise. When code and proposal disagree,
  that is a candidate bug, not a guide detail.
