# UTERM-045 M4 wheel change holds

<!-- session-report owner: work-queue coordinator, 2026-12-04 -->

This is the second row of the run. Its state, the plan's best guesses, and what fired live in
`20261204-uterm-060-m5-cmd-t-stall-evidence.md`.

## M4 The wheel change holds in CI

### Commits

- "Close the launcher scroll flake after 33 clean CI runs of the shared wheel"

### The recount

The implementer recounted from the evidence script's cache under `.build/ci-waiting-evidence`. It used the per-job
summaries and each job's test lines. No new GitHub reads were needed.

- The launcher test ran in `app (1)` in all 76 logged attempts since "Send every UI test wheel through one settled
  call" landed at 2026-11-28T00:01:18Z. It passed in all 76, and failed or went unfinished in none.
- The 33rd consecutive clean attempt was run 46249520976. Its launcher job finished at 2026-11-29T10:11:34Z. The count
  of 33 was met there.
- 19 cancelled jobs have no log. 13 ran in shards 0 and 2, which never hold the test. 6 ran in shard 1, all after the
  33rd attempt. Run 46709053149 ended after 2 minutes, before the test could start, so it is neutral. The other five
  ran past the test's usual start, and the cache cannot show whether the test began. They are treated as breaking for
  the "streak ending now" figure only, which is 11 under that reading.
- "Met" means 33 consecutive clean attempts at any point since the change, as M3 read it. The Rule moves a Fixed entry
  back only on a sighting, and a cut-off job is not a sighting.

### What landed

- The launcher entry in `spec/flaky-tests.md` moved to Fixed, naming all three fixes and the count met.
- M4 is DONE with an As built block. UTERM-045 is `implemented`, the index says so, and the row moved to `history.md`.
- `scripts/ci-waiting-evidence.sh` lost the launcher check, as CLAUDE.md asks when a waiting row finishes. The
  shortcut and time-limit checks are unchanged.

### Checks

| Check | Result |
| --- | --- |
| `bash -n scripts/ci-waiting-evidence.sh` | clean |
| `shellcheck` | one SC2016 info, the same as before the edit |
| `make check` | passed |
| `proposals.py check` | no findings |
| `proposals.py freeze` | no hunk in UTERM-045. The same pre-existing `other` hunks as the first row |
| Offline run of the script with a stub `gh` | the shortcut and time-limit sections print, and the launcher block is gone |
| `make ci-waiting-evidence`, sandbox off | the same, against GitHub |

### Check scope

The scope is the plan's list. No UI or package suite was run, since no changed path reaches app, package, or UI test
code. The reach check by a fresh design critic found none. Nothing widened.

### Review

- Reach check: none.
- ADR impact: no conflict, and no uncovered decision that earns an ADR.
- Reviewer: the recount was re-derived and confirmed, and the "met at any point" reading holds.
- Reviewer, fixed: the As built block pointed at "the" 2026-12-04 Decision Log entry, and there are two. It now names
  the entry on cancelled jobs.
- Reviewer, dismissed: a note on jobs after the stated cutoff of 2026-12-05T01:36:23Z. The entry states its cutoff.
  The one later launcher-shard failure, run 47458505040 `app (1)`, never started the test, so it is neutral.
- The row has one milestone, so the milestone review covered the whole row. The run's final review also serves as this
  row's review. The finish edits landed with the milestone commit.

### Other

- `.cg.yaml` gained `shellcheck` on cg's allow list, from this run's checks. It is committed on its own.

## Final review

The final review covered both rows, with an ADR review. Another session's commit inside the range, "Fix flakes when CI
sees them, or trace them until they can be fixed", was left out. The range adds or edits no ADR. ADR impact found no
conflict and no candidate.

- Fixed: `CLAUDE.md` "Queue Rows That Wait on CI" still described the clean count the command printed. The launcher
  check is gone, so the bullet now says only that the command lists jobs with no log for a person to judge.
- Fixed: the M4 commit's body named the proposal and opened with the past state. It was reworded before any push, with
  its tree, author, and date kept.
- Fixed: the UTERM-060 Decision Log entry had a 175-column line. It is rewrapped, and its sentences are split.
- Fixed: the launcher entry under Fixed ended with a Status bullet the other Fixed entries do not carry. It is now a Fix
  bullet with the same facts.
- Left as is: the M5 commit's body opens "The evidence check fired on a failure of...". The reviewer rated it mild.

`proposals.py check` reports no findings after the fixes. `freeze` shows no hunk in UTERM-045 or UTERM-060.
