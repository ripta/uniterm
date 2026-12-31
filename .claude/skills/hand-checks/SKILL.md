---
name: hand-checks
description: Update the hosted hand checks. Find every check the reports and proposals left to the user that has no record of being done. Automate what a test can prove, turn looks into UI-test screenshots for a person to review, and write step-by-step guides only for what needs real hardware or VoiceOver. Writes them to the content folder that the hand-checks site publishes. Also ingests the results testers record. Triggers: "regenerate the hand checks", "update the hand checks", "what hand checks are outstanding", "retake the review screenshots", "ingest these hand-check results".
---

# Hand checks

A hand check is a check no automated test can make. A person uses real hardware, VoiceOver, a Keychain prompt, Finder
or Spotlight, or judges the feel of a gesture. Runs and reports leave checks "to the user", and nothing else tracks
them. This skill finds the open ones and sorts them three ways:

- What a test can prove, a UI test or a package test proves. It never reaches a tester.
- A look that needs no special hardware becomes a screenshot review. A UI test drives the state and keeps the
  screenshots. A person judges them on the site, and never repeats the steps. The agent builds the mechanics and makes
  no judgment of the look.
- What is left is a hand check, with a guide, pages, and fixtures.

## Where things live

| Place | Holds |
|---|---|
| `~/projects/uniterm-hand-checks-content` | The content: `project.json`, `checks/`, `reviews/`, `pages/`, `fixtures/`. A git repo |
| `~/projects/hand-checks` | The site that publishes it, and `docs/authoring.md`, the guide every check follows |
| This skill's `assets/` | `collect-reviews.py`, which moves screenshots from a UI run into the content |

Read `docs/authoring.md` and "What a project supplies" in the site's `README.md` first. They hold the formats and the
rules for a check. The main one is that a tester never types a command, runs a script, or needs a checkout.

Edit the content folder in place. Its git history holds the earlier versions, so start only when `git status` there is
clean. When it is not, show the user what is uncommitted and ask. The folder is outside the sandbox's write list, so
write with the file tools, or run the command without the sandbox.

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
- Results testers recorded. Ingest them first, per "Ingesting results".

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
  `"kind": "review"` entry.
- **hand**: it needs what no test reaches. Keep it as short as the need allows.
- **drop**: it checks a dependency's own behavior, such as WebKit or MapKit, and not what uniterm does with it.

Then compare with the checks already in the content folder. Re-verify each one that is still outstanding against
current code. Remove a check whose candidate is now done or obsolete, with its `reviews/<id>/` folder.

Show the user the buckets in chat before writing guides, then go on without waiting unless something needs a
decision.

## 3. Write the checks

Split the candidates into at most 6 groups along proposal lines, and start one `general-purpose` agent per group in
parallel. Give each the brief at the end of `docs/authoring.md`, filled in with its candidates and their sources by file
and line. Add these uniterm rules to it:

- The app's source is `App/` and `Packages/UnitermKit/Sources/`. Take every menu title, command name, shortcut, setting
  label, and message from there and the proposals.
- An id is `<proposal>-<milestone>-<slug>`, such as `uterm-005-m2-mixed-content-warning`. Files for a proposal go under
  `pages/<proposal>/` or `fixtures/<proposal>/`.
- Every check has a `source`, naming the document and section it came from, and a `status` of `no-record` or `partial`.
  A review also has a `test`, as `Class/method`.
- `needs` uses only the words in `project.json`.
- Read the Decision Log and any later proposal that superseded part of this one. Expected results describe current
  intended behavior, not superseded text. When code and proposal disagree, report a candidate bug.
- A UI test's clicks and key presses go through the window server, so "a test can only build the event" is true of
  package tests, not of UI tests.
- Edit nothing in the uniterm repo, and do not commit.

The **automate** and **review** candidates are code. Write their tests in this repo, and commit them like any other
test. A review's test calls `keepForReview(element, check: "<id>", name: "<name>")` once per screenshot. It captures
uniterm's own element, never the screen.

## 4. Take the review screenshots

The site has no sign-in, so anyone with its address sees the screenshots. Take them only in the UI-test VM. They then
show the VM's account, `admin@Manageds-Virtual-Machine`, and never the user's.

1. Pick the reviews to retake: the new ones, and those whose look a change since their `manifest.json` commit could
   reach. The user may ask for all of them.
2. Run their tests with `make test-app-select UI_TESTS='...'`. Take the names from the `test` field of each review's
   `manifest.json`, without the `()`. A `check.json` may leave out a Dark variant, and a review with a screenshot missing
   is skipped. When this Mac's saved choice is `host`, add
   `UI_TEST_RUNNER=vm`. When the VM cannot start, say so and leave the old screenshots. Never take them on the host.
3. Collect right after the run, before the next one replaces its results. Run without the sandbox:

   ```
   python3 .claude/skills/hand-checks/assets/collect-reviews.py --content ~/projects/uniterm-hand-checks-content
   ```

   It refuses a run made on a real Mac, and a screenshot whose text shows this Mac's account, full name, or host names.
   It leaves a screenshot alone when every pixel matches the kept one.
4. Read its report of what changed, and look at each picture of a difference:
   - A change that uniterm's own changes explain is kept.
   - A small change with no such reason goes to the user, with its pixel count, its box, and the path of the picture.
     Never drop one for being small. A one-pixel border can matter more than a large repaint.
   - When the user calls a change noise, such as a blinking cursor, restore the whole review with
     `git restore reviews/<id>`, so its stamp still matches its pictures. Then make the test hold still.
5. Commit the kept reviews before collecting from another run. The collector refuses to write over uncommitted ones.

## 5. Verify the writers' work

Writers read code but never run the app, so their reports carry claims to check:

- Every bug a writer reports: check it against the code before filing. File confirmed ones in `spec/bugs/` per the
  project's bug format, add an index row, and commit each in its own commit. A claimed bug can be intended behavior,
  so read the code's own docs first.
- Anything a writer could not confirm in code stays hedged in the check's notes, so testers record what they see.
- Search the pages and fixtures for personal paths and names.
- Read every step as a tester who cannot run code.

Then validate, and fix every problem it lists. Always pass `--out`, since the default is what the next deploy serves:

```
node ~/projects/hand-checks/bin/publish.mjs ~/projects/uniterm-hand-checks-content \
  --commit 0000000000000000000000000000000000000000 --app-url https://example.invalid/app.tar.xz \
  --out "$TMPDIR/hand-checks-trial"
```

Commit in the content repo by path. Never push it, and never run `make deploy`, unless the user asks. A deploy is public.

## 6. Report

Tell the user:

- the check count by proposal, and what changed: new, carried over, done, obsolete
- the screenshots retaken, how many changed, and any change that waits on their answer
- bugs filed, by file name, and claimed bugs that proved to be intended
- that publishing is next, with the steps in the content folder's `README.md`

## Ingesting results

`make pull-results` in `~/projects/hand-checks` writes one `results-<tester>-all-<date>.json` per tester into `results/`.
Its format is `hand-check-results`. A file from the old offline page has the format `uniterm-hand-check-results` and the
same fields. For each result:

- **Pass**: add an As built line to the proposal's milestone, such as "On <date> <tester> ran the hand check <id> on
  <commit>, and it passed." Use the stamp's commit and the result's date.
- **Pass with changes**: the note is UI feedback. Build it as polish under the project's UI Feedback rule.
- **Fail**: reproduce it, then fix it or file it in `spec/bugs/`.
- **Couldn't run**: the check stays outstanding. Note what blocked it.
- **Looks good**, on a screenshot review: add an As built line, such as "On <date> <tester> reviewed the screenshots of
  <id>, taken on <commit>, and they look right."
- **Needs changes**, on a screenshot review: the comment is UI feedback. Build it as polish, then retake the
  screenshots for another review.

As built lines name a commit by its subject, never by its SHA.

Commit the proposal edits by path. Never commit a results file.

## Pitfalls seen before

- Only a Debug build honors the `UNITERM_` isolation variables, so the site must publish the Debug build. A Release
  build would run every "isolated" check against the tester's real settings.
- Testers' ticks are stored by each expected item's place in its check. Keep the order and wording of the `expected`
  items of a check that has results, and add a new item at the end.
- `launch: real` checks are for Finder, Dock, and Spotlight launches. Launch Services picks whichever uniterm.app it
  registered, so other copies must be quit.
- A check that asked a tester to crash the app three times inside its restore window could not be run by hand. Nor
  could checks that read file and process state across three terminal tabs. State results and timed parts go in
  automated tests.
- Writers sometimes tune a check to current code where the proposal says otherwise. When code and proposal disagree,
  that is a candidate bug, not a guide detail.
- Review screenshots taken on the host once showed the user's account and machine names, and were bound for the public
  site.
