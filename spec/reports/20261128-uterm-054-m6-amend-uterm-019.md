# UTERM-054 M6: amend UTERM-019

Started 2026-11-28, as the third row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row has no dependencies. Its base is "Mark UTERM-042 implemented and move its row to history". M6 edits only
UTERM-019's text.

## Best guesses from the plan

- M6 edits two UTERM-019 decisions marked `**Decided by:** user, 2026-11-27`: "Widened browser read and browser
  navigation" and "Permission descriptor format". The user kept the UTERM-019 amendment on 2026-11-22 and accepted
  UTERM-054. The 2026-11-27 decision covered versions and editions only. So M6 applies both decisions: one pane capture
  power, at an internal edition. It adds no Pending override. If wrong, those two decisions would keep "browser capture"
  until the user rules.
- The capture power's descriptor name is `pane-capture`. Whichever proposal ships first adds it, per UTERM-054's
  Impacts.
- UTERM-019 M1 and M4 have not shipped, so M6's "if M1 or M4 shipped first" checks are recorded as not applying.

## UTERM-054 M6

### What was done

- UTERM-019 names one pane capture power, `pane-capture`, for every applet. No browser capture kind is left. This
  covers "Permissions", the two user-decided decisions, "Who builds the permission descriptor rules", the risks, M1,
  M3, and M4. In the two user-decided decisions only the capture wording changed. Their version and edition sentences
  and their `**Decided by:**` lines are word for word.
- `:browser/snapshot` left the capability set. UTERM-019 M4 builds no snapshot command. Its full-page render and clamp
  checks moved to UTERM-054 M2, which builds that route.
- "Commands that wait" names UTERM-054's held ScriptWire capture reply as a second wait. It is a host call, not an
  applet `mayWait` command.
- PDF, find, and cookie results keep their own browser read-result. Exec drivers' browser snapshot moves to UTERM-055.
- UTERM-054's own text now says its M2 builds the full-page route and clamp, unconditionally.
- The power's review text names PDF output and find in page from its first edition. So an approval never gains them
  later, whichever proposal ships first. This answers ADR-14 P10.
- The "if UTERM-019 M1 or M4 shipped first" checks did not apply, since neither has shipped.

### Implementer best guesses

- The descriptor name `pane-capture` appears once, in "Who builds the permission descriptor rules". Everywhere else
  the text says "pane capture power".
- Snapshot handles no longer count toward UTERM-019's per-tab handle cap, since the host capture has its own caps.

### Review

- Reviewer: every M6 check is met.
  - CONFIRMED, fixed: UTERM-054 still named UTERM-019 as the owner of the full-page route and clamp in seven places,
    and kept a stale "if UTERM-019 M1 ships first" conditional.
  - CONFIRMED, fixed: the "Capability names" skew bullet lost its 2026-11-27 marker from UTERM-063. Restored.
  - Fixed: UTERM-054's Updated date, and a split list in "Commands that wait".
- adr-impact: PLAUSIBLE ADR-14 P10 gap. If UTERM-054 M5 shipped the power first, UTERM-019 M4 could widen it to PDF
  and find with no new approval. Fixed by the first-edition review text. Consistent with ADR-11, ADR-13, and the rest
  of ADR-14. A held host reply with no applet slot was raised as uncovered. It did not pass the ADR bar, since one call
  uses it.

### Checks

- `proposals.py check`: only the queue-row move. `freeze`: only the hunks from before the run.

## Row review

- Reviewer: nothing blocking. UTERM-019, UTERM-054, and UTERM-055 agree at HEAD. The two user-decided decisions changed
  only in capture wording.
  - CONFIRMED, fixed: UTERM-054's Context still said UTERM-019 M4 plans a browser snapshot.
  - PLAUSIBLE, fixed: UTERM-020 disclaimed deciding "UTERM-019's snapshots". It now names UTERM-054's host capture.
    UTERM-020 is accepted and not frozen, so this was a plain amendment.
  - Dismissed: UTERM-019's "Permission descriptor format" Original question still says "the four permissions". An
    Original question records what was asked at the time, so it stays as written.
- adr-impact: the ADR-14 P10 gap is closed by the first-edition review text in both proposals. No other conflicts.
