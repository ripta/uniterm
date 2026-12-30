# History

| Milestones | Depends on | Note |
|------------|------------|------|
| UTERM-001 M1-M10 | None | M9 is the user's visual check |
| UTERM-002 M1-M3 | None | |
| UTERM-013 M1-M2 | UTERM-002 M1 | Needs the command registry UTERM-002 M1 builds |
| UTERM-014 M1 | None | Review fixes from the user's hands-on check |
| UTERM-015 M1-M3 | None | Split at M3: M4-M7 wait on UTERM-004 M6's approval flow and permission set, and M8, a hand check with no dependency, is also left |
| UTERM-015 M8 | None | The user records the sender each Finder and Dock path reports, and checks a Finder drag onto the app icon and a Dock drop by hand. Its result can reopen "Opens that arrive through Launch Services" before M7 builds on it |
| UTERM-009 M1-M4 | None | |
| UTERM-008 M1-M2 | None | Split at M2: M3 needs the exec driver and applet command hook from UTERM-004 M3 |
| UTERM-016 M1-M3 | None | Built from the map review outside the queue. M4 waits on UTERM-008 M3 |
| UTERM-017 M1-M3 | None | Sets the notice contract the queued viewers and UTERM-004 build on. M2 lands before UTERM-004 adds driver stderr |
| UTERM-005 M1-M7 | None | Split at M7: M8 needs the control permissions from UTERM-004 M6 |
| UTERM-006 M1-M3 | None | Split at M3: M4's control and exec support need UTERM-015 M4's read power |
| UTERM-007 M1-M4 | None | Split at M4: M5's remote commands need UTERM-004 M3 |
| UTERM-003 M1-M5 | None | |
| UTERM-004 M1-M6 | UTERM-003 | Needs the host API and listener UTERM-003 builds. Placed right after it to close the same-user control window UTERM-003 M3 opens |
| UTERM-021 M1-M5 | None | |
| UTERM-007 M5 | UTERM-004 M3 | Split from M1-M4: waits on remote-controlled panes and the applet command hook from UTERM-004 M3 |
| UTERM-015 M4-M7 | UTERM-004 M6 | Split from M1-M3: M4's read power, M5's approvals, and M7's Launch Services approvals need UTERM-004 M6, and M5 needs UTERM-003 M3, which that row follows |
| UTERM-006 M4 | UTERM-015 M4 | Split from M1-M3: waits on UTERM-015 M4's read power, after UTERM-003 M2 and UTERM-004 M3 |
| UTERM-036 M1 | None | Landed with the ADR-12 retraction, before the proposal was filed |
| UTERM-008 M3 | UTERM-004 M3 | Split from M1-M2: waits on the exec driver and applet command hook from UTERM-004 M3 |
| UTERM-005 M8 | UTERM-004 M6 | Split from M1-M7: waits on UTERM-004 M6, which builds descriptor format 2 for M8's browser permissions |
| UTERM-037 M1 | None | Follows ADR-12's retraction through the browser's remote commands, which UTERM-005 M8 just built |
| UTERM-038 M1 | None | Follows ADR-12's retraction into the map's set-region and the browser's layout seed |
| UTERM-022 M1-M4 | UTERM-021 M4 | M3's question-only session builds on UTERM-021 M4's strict mode, begins, and command authentication |
| UTERM-022 M5 | UTERM-022 M4 | The user's own checks in the running app, split from M2 and M4 |
| UTERM-045 M1 | None | Split from M2: M1 writes the closing rule and recounts the launcher test's clean CI runs. M3 carries the count |
| UTERM-044 M1 | None | Shards CI's UI tests first, so every later row gets a shorter run and a shorter flake rerun |
| UTERM-060 M1-M3 | UTERM-044 M1 | M1's kept-log upload builds on UTERM-044 M1's per-shard jobs, so it is built once |
| UTERM-046 M1-M2 | UTERM-045 M1 | Its flaky-entry checks close by the rule UTERM-045 M1 writes into `spec/flaky-tests.md` |
| UTERM-046 M4 | None | Split from M3: the product's kills move to the guarded signal call, and M3's sender wraps that call |
| UTERM-044 M2 | UTERM-044 M1 | Needs a pushed CI run of M1's shards |
| UTERM-060 M4 | UTERM-060 M3 | Needs a pushed CI run of M1's kept-log upload |
| UTERM-046 M3 | UTERM-046 M2, UTERM-046 M4 | Split from M1-M2 and M4: moves test sites onto M2's fixture handle and M4's guarded call |
| UTERM-045 M3 | UTERM-045 M1 | Split from M1: the count gates M2. It advances only as pushed CI runs accumulate. A later run recounts |
| UTERM-045 M2 | UTERM-045 M3, UTERM-044 M1 | Split from M1: starts once M3's clean count is met. After UTERM-044 M1, so its own count runs on shards and never spans that landing |
| UTERM-063 M1-M2 | None | Placed before UTERM-043 M1, the first row that changes an external wire. In-place wire changes below it land after M2 |
| UTERM-044 M3 | UTERM-044 M2 | Needs a shard to fail on CI. It advances only when one does |
| UTERM-060 M6 | UTERM-060 M4 | Needs a shard to fail on CI. It advances only when one does |
| UTERM-067 M1-M2 | None | Before UTERM-032 M2, which stores folder approvals in the one store M2 builds. Beside UTERM-063 M1-M2, so the two store breaks can ship together |
| UTERM-043 M1 | None | Split from M2: M1 builds only on today's control code. M2 checks it against newer features |
| UTERM-041 M1-M2 | None | |
| UTERM-023 M1 | None | Fixes `20261115-loader-variables-reach-hardened-command-with-sip-off`. Placed first among the runnable rows so every later run path starts with a clean loader environment |
| UTERM-042 M1-M3 | UTERM-041 M2 | M2 builds on UTERM-041 M1's tab bar and markers. M3 builds on its chip. M1 needs neither |
| UTERM-054 M6 | None | Split from M1-M5: M6 amends UTERM-019 and must land before UTERM-019 M1 ships |
| UTERM-054 M1-M4 | None | Split from M5 and M6: M1-M4 need nothing from UTERM-019. M2 builds the full-page route if UTERM-019 M4 has not |
| UTERM-018 M1-M2 | None | Split from M3-M5: M1 builds the walk and the shared metric that UTERM-061 and UTERM-064 reuse. M2's links open browser tabs, which need no viewer tabs |
| UTERM-069 M1-M2 | UTERM-063 M2, UTERM-067 M2, UTERM-054 M4 | Placed before UTERM-019 so every program-facing row builds on the three source kinds and without Grant Access. Needs UTERM-054 M4's terminal tab owners for a tab source's scope |
| UTERM-023 M2 | UTERM-023 M1 | Needs a CI package job to run M1's probe on a SIP-off runner. It advances only when `make ci-waiting-evidence` reports the probe's `loader-probe:` line |
| UTERM-064 M1 | UTERM-069, UTERM-018 M1, UTERM-054 M4, UTERM-063 M2 | Placed before UTERM-019 and every program-facing row, so they build on named targets and opaque identities once. Uses UTERM-018 M1's nearest-pane metric, moved up for it. UTERM-062 waits on it |
| UTERM-047 M1-M2 | None | Placed after UTERM-069 and UTERM-064 M1 so a source's key and label cover external programs. It needs nothing from them |
| UTERM-070 M1-M4 | None | Placed ahead of UTERM-062 M1, which rebuilds the source-swap path. It is early because a failed chosen open saves the bad path today. It needs nothing from UTERM-062. Split from M5, the user's own check |
| UTERM-019 M1-M2 | None | Split from M3: M1-M2 need nothing from UTERM-041 or UTERM-042 |
| UTERM-019 M3 | UTERM-041 M1, UTERM-042 M2 | Split from M1-M2: M3 publishes the run-end marker. It needs UTERM-041 M1's slot and UTERM-042 M2's "Rebuild Tab" menu, so the marker never ships without a way to rebuild the tab |
| UTERM-054 M5 | UTERM-019 M3 | Split from M1-M4: M5 needs UTERM-019 M3's handles, read-result, and byte type |
| UTERM-019 M4-M6 | None | Split after M3: these follow M3 in order and need nothing more from these proposals |
| UTERM-070 M5 | UTERM-070 M4 | The user's hands-on check of the four viewers in the running app. It advances when the user reports the check |
| UTERM-020 M1-M9 | UTERM-019 M6 | Its Dependencies name UTERM-019 whole, including trusted input. M1 starts after UTERM-019 M1. M1-M4 are done. M5-M9 build on the hidden bridge, per the user's decision of 2026-11-30 on host ingress |
| UTERM-032 M1-M2 | None | |
| UTERM-034 M1 | UTERM-032 | M1 amends UTERM-032's input-file sections and moves its input-file mark onto the bytes the command reads |
| UTERM-057 M1 | UTERM-034 M1 | Reuses the chunk messages UTERM-034 M1 builds. Its ScriptWire change lands in place at version 0, after UTERM-063 M2 |
| UTERM-024 M1-M2 | UTERM-032 | New permission kinds follow UTERM-032's rule on where a kind may appear |
| UTERM-030 M1-M2 | UTERM-032, UTERM-024 | Slide images load from UTERM-032's granted folder. The Markdown page opts in to UTERM-024's controller keys |
| UTERM-025 M1 | UTERM-024, UTERM-030, UTERM-032 | The presenter needs UTERM-024's commands and keys, UTERM-030's slides, and UTERM-032's deck argument |
| UTERM-026 M1-M4 | UTERM-024, UTERM-025, UTERM-032 | The presenter view extends UTERM-025's controller across two windows |
| UTERM-026 M5 | UTERM-026 M4 | The user's hands-on checks. Never queued. Closed on the recorded hand-check results |
| UTERM-028 M1 | UTERM-024, UTERM-063 M2 | Exec drivers gain UTERM-024's commands, keys, and events. Its frames land in place at version 0, after UTERM-063 M2's strict decoders |
| UTERM-065 M1-M2 | UTERM-063 M2 | Its read frames land in place at version 0, after UTERM-063 M2's strict decoders. Placed after UTERM-028 M1, the other driver frame work, now in history |
| UTERM-066 M1 | UTERM-063 | Split from M2-M3: the package declaration lands in place at version 0, after UTERM-063's reset. Placed beside UTERM-065, the other driver work |
| UTERM-055 M1 | UTERM-028 M1, UTERM-054 M5, UTERM-019 M3 | Needs UTERM-028 M1's driver grant and queued-frame drop, and UTERM-054's capture. Its frames land in place at version 0, after UTERM-063 M2, as UTERM-028 M1's did. UTERM-019 M3 gains the check for the `data` and `offset` keys, and builds the read hold M1 reuses. UTERM-054 M5 builds the read-scope rule for `20261122-capture-bypasses-image-viewer-read-scope` |
| UTERM-045 M4 | UTERM-045 M2 | Needs clean CI runs after M2 lands. It advances only when `make ci-waiting-evidence` reports the launcher test clean to M2's count |
| UTERM-066 M2-M3 | UTERM-066 M1, UTERM-067 M2, UTERM-028 M1, UTERM-055 M1, UTERM-065 M2 | Split from M1: M2 remembers the command, capture, and read-scope powers those rows build, and stores driver approvals in UTERM-067 M2's one store. M3's verified scripts keep remembered approvals, so M3 follows M2 |
| UTERM-075 M1-M2 | None | Placed ahead of UTERM-039, UTERM-062, UTERM-018 M3-M5, and UTERM-049, whose tab opens it bounds and amends in place. Before UTERM-076, which keys its icon bucket on this source key |
| UTERM-076 M1-M2 | UTERM-024 M2, UTERM-032, UTERM-075 M1 | Needs UTERM-024 M2's read, events, and keys, UTERM-032's rule on where a kind may appear, and UTERM-075 M1's source key |
| UTERM-043 M2 | UTERM-019 M6, UTERM-024, UTERM-028, UTERM-041, UTERM-042 | Split from M1: each check runs when the feature it names has landed. UTERM-019 M3 precedes M6 in its rows |
| UTERM-061 M1 | None | Reuses the shared nearest-pane metric and tie rule that UTERM-018 M1 builds |
| UTERM-061 M2 | UTERM-061 M1 | Split from M1-M2: M1 landed. M2 is the user's own check in the running app, including hover-select with a browser pane open |
| UTERM-076 M3 | UTERM-076 M2 | Split from M1: checks that need the user's display hardware and menu bar settings |
| UTERM-040 M1-M3 | None | |
| UTERM-039 M1 | None | |
| UTERM-033 M1 | None | |
| UTERM-048 M1 | None | Split from M2-M5: the shared snapshot needs nothing from UTERM-041 or the open bugs |
| UTERM-050 M1-M3 | None | Fixes `20261122-terminal-directory-check-blocks-main-thread.md`, which holds UTERM-048 M2 |
| UTERM-048 M2-M5 | UTERM-041 M1 | Split from M1: M3's tab IDs and M5's markers need UTERM-041 M1. |
| UTERM-051 M1-M3 | None | |
| UTERM-029 M1-M3 | UTERM-024 M2, UTERM-025, UTERM-026 M2, UTERM-030 M2, UTERM-032 M1 | Extends the presenter with UTERM-026's notes window, UTERM-030 M2's slide images, and UTERM-032 M1's input file |
| UTERM-052 M1-M2 | None | |
| UTERM-053 M1 | UTERM-041 M1, UTERM-052 M2 | Needs UTERM-041 M1's scrolling tab bar and UTERM-052 M2's record choke point |
| UTERM-068 M1-M4 | UTERM-053 M1 | Per-tab rule installation builds on UTERM-053 M1's tab work, so it never grows with the tab count. The macOS 26.0 proofs split into M5, because the run had no 26.0 machine |
| UTERM-059 M1 | UTERM-052 M2 | Needs UTERM-052 M2's saved-state revision. Placed after UTERM-053 M1, so every write to the terminal's tabs reaches the one place the revision observers watch |
| UTERM-058 M1-M3 | UTERM-053 M1 | M1 measures after UTERM-053 M1's read-through view. Placed after UTERM-059 M1, so M2's terminal ID map joins a terminal whose writes already move the revision |
| UTERM-068 M5 | UTERM-068 M2 | Split from M1-M4: needs a machine on macOS 26.0 to run M1's navigation and budget proofs and M2's packaged-asset checks |
| UTERM-062 M1-M5 | UTERM-063, UTERM-064 | UTERM-006 M5 must name a tab before it is built, which UTERM-065 carries. Split from M6, the user's own check |
| UTERM-071 M1-M3 | None | |
| UTERM-072 M1 | None | |
| UTERM-073 M1-M2 | None | |
| UTERM-074 M1-M2 | None | |
| UTERM-062 M6 | UTERM-062 M5 | Split from M1-M5: the user's hands-on check of tabs in the four viewers in the running app. It advances when the user reports the check |
| UTERM-006 M5 | UTERM-065 M2, UTERM-062 M4 | Split from M1-M4: a driver's `show` and stepping need UTERM-065's read grant, and name a tab, so M5 follows UTERM-062 M4's image viewer tabs |
| UTERM-018 M3-M5 | UTERM-062 M5 | Split from M1-M2: a routed open adds a tab under UTERM-062, so these start once every viewer takes an open as a tab |
| UTERM-049 M1-M3 | UTERM-018 M5 | M2 routes through UTERM-018's walk when no pane takes a tab file in place. M3's program open uses UTERM-018 M5's script file open |
| UTERM-010 M1-M7 | UTERM-054 M5, UTERM-051 M2 | M1's pane screenshot check needs UTERM-054 M5's capture power for programs. M5's sidecar read uses UTERM-051 M2's off-main restore step |
| UTERM-060 M7 | UTERM-060 M6 | Split from M6: needs a CI `app` job to reach its time limit. It advances only when `make ci-waiting-evidence` reports one |
| UTERM-082 M1-M5 | None | M6 has its own row, since it needs CI shard runs of the landed work |
| UTERM-082 M6 | UTERM-082 M5 | Split from M2-M4: needs CI shard runs of the landed M2-M4, and the run never pushes |
| UTERM-082 M7 | UTERM-082 M6 | Needs the user's approval to push a throwaway branch whose test names an app outside the build |
| UTERM-078 M1-M2 | None | |
| UTERM-080 M1-M4 | UTERM-078 M2 | M4 returns a blocked fullscreen page to its pane, so it needs the fullscreen that UTERM-078 M2 adds |
| UTERM-077 M1 | None | |
| UTERM-079 M1-M2 | None | |
| UTERM-081 M1-M2 | None | |
| UTERM-083 M1 | None | |
| UTERM-084 M1-M4 | None | |
| UTERM-085 M1-M6 | None | |
| UTERM-087 M1-M2 | None | Probes and the empty applet. Split so the probe results are read before the listing is built. The network share probes need a share, and the folder permission probe may need someone to see a prompt |
| UTERM-087 M3-M6 | UTERM-087 M2 | A browsing explorer: listing, navigation, tabs, and refresh. Nothing in it changes a file |
| UTERM-087 M7-M8 | UTERM-087 M6 | Folder routing and dragging out. Split from the rows that write files |
| UTERM-089 M1-M9 | None | Every milestone an agent can build. M10 is a row of its own, since it needs the user |
| UTERM-092 M1-M3 | None | |
| UTERM-088 M1-M3 | None | The selection, the nightly run, and both test maps. M4 is a row of its own, since it needs time on CI and the user |
