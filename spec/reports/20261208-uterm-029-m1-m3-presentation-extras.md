# UTERM-029 M1-M3: presentation extras

This is the first row of the `/work-queue next 3` run that started on 2026-12-08. It carries the run state. The
other rows have their own reports: `20261208-uterm-052-m1-m2-browser-description-off-main.md` and
`20261208-uterm-053-m1-bounded-tab-bar-and-refresh.md`.

## Run state

- Base commit: "Narrow UTERM-029's row to the UTERM-026 milestone it needs".
- The run is serial, in the main checkout. No row branches or worktrees. A worktree row needs an install that runs
  in the sandbox, and the Ghostty build does not.
- Specs live in the code repo, so each milestone commit carries its proposal edits and this report.

| Milestone | Run status |
| --- | --- |
| UTERM-029 M1 | DONE |
| UTERM-029 M2 | DONE |
| UTERM-029 M3 | DONE |
| UTERM-052 M1 | DONE |
| UTERM-052 M2 | DONE |
| UTERM-053 M1 | DONE |

No row was held or blocked. The three later milestones landed as "Measure what the browser's description costs at
1,000 to 50,000 tabs", "Keep each browser tab's saved record, and save on a revision", and "Window the tab bar, and
bound the browser's refresh by the change". UTERM-053 M1's wait on UTERM-052 M2 is over.

Planning notes:

- `make ci-waiting-evidence` reported the UTERM-060 M5 and M7 checks as WAITING. Neither row is in this run. The
  first-try count reads 32 of 50, so that check is still WAITING. GitHub would not serve 26 app jobs' logs. They
  bear only on UTERM-060, so the run left them unread.
- The plan asked no questions. Every proposal is `accepted`, and no dependency is blocked or awaits a deploy.

## Best guesses from the plan

- **Where Go to Slide's index shows.** UTERM-029's Revisit hook on UTERM-026 M2 has fired. With a notes window open,
  the index and the typed number show there. With none, they show in the slide pane and the status bar, as M1's
  checks say. Rests on "Go to Slide" and the Impacts line for UTERM-026. If wrong, the index moves back to the
  slide pane in every case, which is a change to the presenter script alone.
- **The `input-file` edition moves to 1.** `docs/glossary.md` calls a permission kind's edition an internal version,
  and `scripts/check-external-versions.sh` does not read it. If wrong, the edition stays 0 and a remembered approval
  is not asked again.
- **The PDF step budget is measured on this machine.** The proposal names a reference machine and no figure. The run
  states a budget and records the time. A miss files a cache proposal as a draft.

The guesses for UTERM-052 and UTERM-053 are in their rows' reports.

## Checks left to the user

- UTERM-029 M1: a real AZERTY keyboard, if a test cannot drive that layout.
- UTERM-029 M2 and M3: an optional look at a real PDF deck on a projector.
- UTERM-053 M1: a manual VoiceOver session, to record whether VoiceOver reads the bar's children by range.

## UI runs owed

The screen locked at about 02:40 local time on 2026-12-08, while the user was away. Every UI test then failed at
launch. The run built on package-tested work and listed each UI run it owed. The screen unlocked later that day, and
the owed classes ran. The record below comes from the `cg` runs of `make test-app-select` made on 2026-12-08.

| Milestone | UI classes owed | State |
| --- | --- | --- |
| UTERM-029 M1 | `PresentationUITests`, on the tree after the review fixes | run, 8 of 8 pass |
| UTERM-029 M2 | `PresentationUITests`, `TextViewerUITests` | run, see below |
| UTERM-029 M3 | `PresentationUITests`, `ScriptRunUITests`, `ControllerConsentUITests` | run, see below |
| UTERM-029 M3 | a hand run of the app with a PDF and an image folder | owed |

Run RA2YGY ran the four classes first: 58 tests, with 3 failures. `PresentationUITests` passed 8 of 8 and
`ScriptRunUITests` passed 5 of 5. Two `TextViewerUITests` link tests failed, and so did
`ControllerConsentUITests.testADeclaredFilesReviewAndApprovalReachThePanelAndTheWindow`. The cause was a product
regression from the earlier commit "Read and decode the layout off the main thread at launch". A restored window gave
the keyboard to a pane AppKit picked. The fix is the cherry-picked upstream commit "Keep a restored window's saved
focus when it opens into an active app".

Run 7TVTHA ran `ControllerConsentUITests` and `TextViewerUITests` after the fix. `TextViewerUITests` passed 31 of 31.
`ControllerConsentUITests` lost one test. A real Cmd-key press on the hardware keyboard reached the app at 13:32:03
and quit it. The input recording in the kept log shows `source_pid=0`, so no test or script sent it. Run S3GR9T ran
`ControllerConsentUITests` alone, and 14 of 14 passed.

No run of `PresentationUITests` or `ScriptRunUITests` followed RA2YGY. Their passes in RA2YGY came before the focus
fix. Neither class failed there, and the fix touched no code they exercise.

The hand run of the built app with a PDF and an image folder stays owed. It needs the screen and a person.

## Package runs

The full `make test-package` is no longer owed. It passed after UTERM-029, as the subsection below says. It passed
twice more during UTERM-053 M1. The paragraphs that follow record how it stood while the screen was locked.

The full `make test-package` aborted while the screen was locked. A test hangs, the 120 s limit trips, and the process
exits with signal 6. Four full runs hung in four places: `DebuggerTests` twice, `DirectoryResolverTests`, and
`ConsoleGateTests`. Partial runs hung in `ExecLayoutTests` and `FileOpenCommandsTests`. Each of those classes passes
when run alone, and the slice of classes named A to D passes whole. None of the hung tests reaches M2's code. Most
drive a real web view or a real window.

The cause is not proved. The locked screen is the likely one, since the hangs started with the lock and move between
window-backed tests. The base commit was not tried, because that needs a second checkout. A passing rerun would prove
nothing, so none is claimed.

| Milestone | Package run owed | Run in its place |
| --- | --- | --- |
| UTERM-029 M2 | full `make test-package` | the 14 classes the change touches, plus the reach check's classes |
| UTERM-029 M3 | full `make test-package` | the 28 classes the change touches, plus the reach check's classes |

### The full suite passed later

At about 09:45 local time the full `make test-package` ran to its end on the tree that holds all of UTERM-029, plus
UTERM-052 M1's new test file. It ran 6,125 tests with 0 failures and 19 skips, in 871 s. That pays the two rows
above.

### The hangs: what is known now

This subsection supersedes the earlier one, which called the hangs unexplained and left the locked screen as the
likely cause. All six aborted package runs show the test process at the 70 dispatch-thread soft limit. Each thread is
blocked in `-[NSAnimation _runBlocking]`. What starts those animations is still unknown. The locked screen is not the
cause, since the suite passed while the screen was still locked.

The test runner now logs thread counts and keeps a capture under `.build/test-hangs`. That is the commit "Keep a hung
package test's evidence and log its dispatch threads". The next hang will name the animation's owner. A passing rerun
proves no fix. This stays an open flake, listed for the user in the final report.

## M1: Go to Slide

Commit: "Jump to a slide by number, or pick one from an index".

### What was built

- The presenter declares five commands on 14 new keys: Go to Slide on the digits, Jump to Typed Slide on Return,
  Clear Typed Slide on Escape, First Slide on Home, and Last Slide on End. That is 22 of the 64 keys allowed.
- A typed number shows in the status bar and clears after 5 seconds, on its own clock apart from the read timeout.
  A step key clears it too. A number out of range leaves the slide and posts the range.
- Go to Slide from the palette shows an index of 12 entries a page, with titles cut to 60 characters and escaped.
  Up and Down move a highlight, the other step keys page, and Return jumps.
- With a notes window open, the index and the typed number show there. With none, the index shows in the slide
  pane.
- A slide's title is its first ATX heading outside a code fence, an HTML comment, or a `<pre>` block.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass, before and after the fix round |
| `make test-package-select` over `PresenterExampleTests ScriptCommandEventTests ControllerKeyTests ControllerConsentTests ControllerCommandsTests ExecCommandFramesTests` | pass, 25 s |
| `make test-app-select UI_TESTS='PresentationUITests ControllerConsentUITests'`, before the fix round | 18 pass, 239 s |
| `make test-app-select UI_TESTS='PresentationUITests'`, after the fix round | 5 fail at launch, three runs; the screen was held, then locked |
| `proposals.py check` | one finding, on UTERM-048, not this run's |

Scope: the plan's list, widened by `ControllerCommandsTests` and `ExecCommandFramesTests`, since the key bound in
`ControllerCommands.swift` changed. The change loosens a declaration bound and touches no stored data, so the
coordinator took no full package run. M2 and M3 each take the full package suite.

The three failed UI runs share one cause, and it is not the change. The first two ran while another session's UI
run held the screen from a worktree. The third ran alone and found `loginwindow` frontmost at every test start. All
five tests failed the same way at `UnitermUITestCase.swift:227`, four of them untouched by this milestone. The rerun
is owed, above. What the fix round changed in the presenter is covered by three new package tests that failed
before their fixes.

### Best guesses

- **The index shows in the notes window when one is open.** From the plan. The proposal is amended, and the fired
  Revisit line is removed.
- **One command may hold 10 keys, up from 8.** UTERM-029 settles the digits as one command, and UTERM-024's bound
  of 8 refused them. UTERM-024's bound came from an autonomous review, so it takes a "Superseded in part by
  UTERM-029" marker and a log entry. The 64-key total stands. If wrong, Go to Slide splits into two commands.
- **A notes window lost while the index shows there closes the index.** The other choice drew the index in the
  slide pane, in front of the audience, at the next key. If wrong, the index moves to the slide pane instead.
- **Page figures.** 12 entries, 60-character titles, and an 800 by 500 pixel pane, computed from the viewer's CSS
  and not measured in a pane of that size.
- **Setext headings are not titles.** Such a slide lists by number.

### Review

- Reviewer: the key bound change is sound, and no M1 check is missing.
  - UTERM-024 still said 8 keys on one command. Fixed with the frozen-proposal route.
  - A notes window that closed mid-index sent the index to the slide pane. CONFIRMED by a failing test. Fixed.
  - A jump cleared the index state before its draw could fail. Fixed, with a test that failed first.
  - A `# x` line inside a `<pre>` block or an HTML comment became a title. PLAUSIBLE, then confirmed by a failing
    test. Fixed. A heading inside a div-style HTML block is still taken as a title, and the As built block says so.
  - "Version skew" had no line for an older app given the new presenter. Fixed.
  - Proposal lines past 120 columns, and two comments. Fixed.
  - Dismissed: the status bar keeps the out-of-range warning while the index shows. The warning is still true, and
    statuses persist until replaced. Bidi characters in titles were dismissed too, since the deck is the user's own.
- adr-impact: no conflict. ADR-13's version-0 carve-out covers the key bound. ADR-14's consent rule holds, since
  a remembered approval is asked again for the new keys. No ADR candidate.

### Restart

The implementer stalled for 40 minutes in the fix round. It had run `awk` and `rg` through the command runner,
which sat on a permission prompt. The coordinator stopped it and resumed it with its context. Later briefs bar
those commands.

### Left to the user

- A real AZERTY keyboard was not driven. Tests cover the palette route, the highlighted index, and the key
  spelling.
- No UI test runs two displays, so the index in a real notes window is proved against a fake host only.

### Freeze hunks from another session

`proposals.py freeze` reports hunks in UTERM-003, UTERM-017, and UTERM-042, all with origin `other`. This run did
not make them, and left them alone. `proposals.py check` reports a Pending override in implemented UTERM-048, also
not this run's.

## M2: PDF page references

Commit: "Draw a PDF page a slide or a document names".

### What was built

- A slide or a Markdown document shows `![](talk.pdf#page=N)` as that page. A name ending `.pdf` in any letter case
  counts. With no `page` key the page is 1. The key counts wherever it sits in the fragment.
- The document helper draws the page with CoreGraphics, under its sandbox. The app never parses the PDF. The app
  opens the file under the folder grant and hands the helper the descriptor.
- One helper runs per draw. At most 2 run at once for a pane, across the shown view and its standby view.
- The app wraps the returned pixels as an uncompressed 32-bit BMP, so it needs no codec. WebKit decodes it.
- A step, a reload, a new document, a closed pane, and a web content process ending all end running draws. A
  cancelled draw is never answered, so the slide keeps its image source.
- The page is drawn again after a resize or a display-scale change, 150 ms after the last event.
- The internal document wire moves from version 1 to 2, so a stale helper is refused at its hello.
- Peak memory for one pane is 256 MB at the 16 million pixel cap: 2 raw pages and 2 bitmaps.

### Step time

`make page-draw-cost` measures from `show-markdown` to the image's load, on a 100-page, 58 MiB PDF made at test time.
The budget, stated first, is 500 ms.

| Page | Time |
| --- | --- |
| 1 | 0.305 s |
| 50 | 0.149 s |
| 100 | 0.137 s |

No step missed the budget, so no cache proposal was filed. The helper measured is the package build with `-O`, not
the signed helper in the app bundle.

### Checks

- `make fmt-check`, `make lint`, `make check`: pass.
- `make test-package-select` over the 14 touched classes: pass, 215 tests, rerun by the coordinator after the fixes.
- Reach check: a fresh critic named `TextAsideLoadTests`, `SlideImageWindowTests`, and `TextViewerAppletTests` as
  classes the change reaches beyond those 14. They pass, in a run of 301 tests that also took `LiveReloadTests` and
  the rest of the text viewer's test target.
- `make test-helper-sandbox`: pass. The shipped helper draws text in a font the PDF does not embed, and an image.
  No new entitlement was needed.
- `make page-draw-cost`: pass.
- `proposals.py check`: one finding, in UTERM-048, not this run's.
- Full `make test-package`: passed later, above.
- `PresentationUITests` and `TextViewerUITests`: owed when the milestone landed. They ran later, above. Two new UI
  tests were written and compiled.

### Best guesses

Each is amended into the proposal with a 2026-12-08 Decision Log entry.

- An older viewer shows alt text for a page reference, and the schema stays 0.0. The check said a newer presenter is
  refused by name. M2 adds no command and no argument, so nothing exists to refuse.
- A PDF outside the deck's folder shows alt text on the slide path. A document the user opened follows the existing
  volume rule, so a PDF above its folder shows. Markdown a program sent shows alt text for every PDF.
- `#zoom=50&page=3` shows page 3.
- The budget is 500 ms, with this machine as the reference.
- The redraw after a display change is proved through a script seam.

### Review

The reviewer found no confirmed defect in shipped code. The ADR check found no conflict with ADR-07, ADR-08, ADR-10,
or ADR-13.

- Fixed: the grant's two live checks had no test that failed without them. Four tests now do, and each was seen to
  fail with its check removed.
- Fixed: the reload test cancelled the draws by hand. It now reloads and watches the first helper die.
- Fixed: the bitmap encode made one extra 64 MB copy, and ran after the draw's turn ended. It now writes once and
  runs inside the turn, so the cap of 2 bounds it.
- Fixed: the bitmap's size arithmetic now reports overflow.
- Fixed: the Decision Log entry lacked its tag, a test line asserted nothing, and the document-path test did not
  prove which page drew.
- Traced, no change: a directory or a FIFO named like a PDF is already refused on the document path. A slide
  rendered first in the standby view is drawn at the pane's size.
- Dismissed: a draw in flight at Revoke runs to its end and is dropped, and the slide shows alt text. That is the
  intended end.

### ADR note

ADR-07 lists PDF as an exception that parses in the app. That covers the PDF viewer. Page references now parse in the
helper, which is stricter. The ADR's wording does not mention this path. No ADR was changed.

### Left to the user

- A real move of the window to a display of another scale.
- An optional look at a real PDF deck on a projector.

## M3: PDF and image-folder inputs

Commit: "Present a PDF or a folder of images".

### What was built

- `uniterm run presenter.janet talk.pdf` presents one slide per page. A folder presents one slide per image, in
  natural name order.
- The command decides the kind from the open descriptor and the canonical name. A directory is a folder input. A
  regular file ending `.pdf` in any letter case is a PDF input. Anything else is text, as before.
- The command never reads a PDF. It sends the open descriptor to the app once the run is admitted. The app checks
  that it is a regular file and reads none of it. The sandboxed document helper reads the page count and outline.
- The command lists a folder itself. It skips dotfiles, entries that are not regular files, and links that resolve
  outside the folder.
- Four script functions join `input-text`: `input-kind`, `input-name`, `input-pages`, and `input-images`. A script
  written for text fails by name at `input-text` when given a PDF or a folder.
- Outline titles fill Go to Slide's index. A page with no title lists by number.
- ScriptWire gains two messages in place at version 0. The internal document wire moves from 2 to 3.

### Limits, all best guesses

| Limit | Value | Past it |
| --- | --- | --- |
| Pages | 5,000 | the run ends with a message |
| Images | 5,000 | the run ends with a message |
| Folder entries looked at | 50,000 | the run ends with a message |
| Outline bytes | 60,000, so it fits one frame | the run ends with a message |
| Outline entries | 20,000 | the run ends with a message |
| Outline depth | 32 levels | the run ends with a message |
| Title | 240 bytes | the title is cut |
| Name tree | 2,000 nodes, 20,000 pairs | a name resolves to nothing, and the page lists by number |

Image extensions are png, jpg, jpeg, gif, webp, heic, tif, tiff, and bmp. A PDF inside a folder deck is not listed.
An image name that is not UTF-8, or holds a control character, is skipped.

### The edition, a plan guess that proved wrong

The plan said the `input-file` edition moves to 1, so an earlier approval is asked again. The move changes nothing.
The `input-file` kind is swapped for the folder kind before any request, review, or store, so no approval holds its
edition. The decision in the proposal was tagged autonomous, so the run decided it again. The edition stays at 0.
The proposal now says an approval is stored as the folder kind, that kind keeps its edition, and nobody is asked
again. That matches the proposal's own risk that a remembered folder shows PDF pages with no new sheet. A test pins
it. The Decision Log entry quotes the five texts it replaced.

### Checks

- `make fmt-check`, `make lint`, `make check`: pass.
- `make test-package-select` over the 28 touched classes: pass, 503 tests, rerun by the coordinator after the fixes.
- Reach check: a fresh critic found no further class the change reaches. It named `ScriptListenerTests` and
  `DocumentHelperTests` as the nearest owners. They pass, with `FramedSocketTests`.
- `make test-helper-sandbox`: pass, with the command's sandbox tests.
- `proposals.py check`: UTERM-029 shows only that every milestone is finished. UTERM-048's finding is not this run's.
- Full `make test-package`: passed later, above.
- `PresentationUITests`, `ScriptRunUITests`, `ControllerConsentUITests`: owed when the milestone landed. They ran
  later, above. Four UI tests were written and compiled.
- The plan's hand run of the built app with a PDF and a folder: still owed, since it needs a person at the screen.

### Best guesses

- The limits, the extension table, and the skipped names, above.
- `input-kind` returns a keyword. `input-pages` returns `{:count n :titles {page title}}`. `input-images` returns a
  tuple of names.
- An outline past its entry or depth limit ends the run. The other choice keeps the pages and the titles read so
  far. The M3 checks say a huge outline ends the run with a message, so the run followed them.
- The mismatch check was amended. Only the identity check is reachable end to end, since it stops a mismatched
  command before any message decodes. The refusal of an unknown message by name is proved at the codec.
- "Reads no PDF bytes" is proved by the descriptor's offset staying 0 and by the wire carrying no file bytes.
- UTERM-032 is frozen and said a folder input is refused. It takes "Superseded in part by UTERM-029" markers.

### Review

The reviewer found no blocking bug. The ADR check found no conflict.

- Fixed: the helper's failure text reached the user's terminal unfiltered. A PDF that took over the helper could
  have sent terminal escape sequences. The app now sends one fixed text per failure kind. The host and the command
  both strip control characters from what they pass on.
- Fixed: no test proved the app refuses a descriptor that is not a regular file. Six host-level tests now send a
  folder, a pipe, a socket, and `/dev/null`, and cover a missing, extra, early, late, and stray descriptor, a
  revoke, and a closed connection. Each counts the process's descriptors back to its baseline.
- Fixed: the outline's entry and depth limits were stated nowhere, and the looping-outline test accepted either
  outcome. The limits are in the docs, and each bound has a test at and past its edge. The name lookup no longer
  rescans the name tree for every entry.
- Fixed: four comments.
- Traced, no bug: host sockets seemed to stay open after the peer closed. The new tests were holding their own
  peer sockets while they counted. The tests now release them first, and count sockets too.

### Left to the user

- An optional look at a real PDF deck and a folder deck on a projector.

## Row review

A fresh reviewer read the three commits as one range. It found no defect at the seams between the milestones.
Percent-encoded names, an upper-case `.PDF`, the folder grant after a Revoke, the cap of two draws under fast
stepping, and an index of 5,000 entries all held.

Commit: "Share one terminal-text filter, and finish the presentation extras".

- Fixed: the filter that strips control characters was written twice, in the app and in the command. It is now one
  function in ScriptWire with its own test.
- Fixed: the page, title, and outline limits are declared on both wires. A test now asserts each pair is equal.
- Fixed: a dead binding in the presenter, a header that described a Markdown-only script, and a "no image"
  message that left out two extensions.
- Fixed: stale lines in the proposal. M2 said the helper version is 2, two Risks spoke of unbuilt work, and "Version
  skew" carried five markers. It now carries one.
- The reviewer could not run `proposals.py freeze`. The fix round ran it. UTERM-029 is not flagged.

UTERM-029 is `implemented`. Its queue row moved to `history.md`. The one check still owed is the hand run, above.

## Side work in this run

These commits are not part of a milestone. Each came from a failure the run met.

- "Keep a hung package test's evidence and log its dispatch threads". It answers the package hangs above.
- "End test fixtures and stopped sessions that outlive their test process".
- "Give the terminal focus before three UI tests type into it". It worked around the focus regression in the three
  failing tests.
- The cherry-pick of the upstream commit "Keep a restored window's saved focus when it opens into an active app". It
  fixes the regression itself.
- "Drop the terminal click the link tests no longer need". It undoes part of the focus commit once the launch fix was
  in. `ControllerConsentUITests` keeps its focus step, because a panel really holds the keys there.

A known bug stays open. `TerminalSessionIntegrationTests.testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity`
kills the test process when selected alone. UTERM-074 owns it.

## Best guesses with no Decision Log entry

UTERM-029 is `implemented`, so it is frozen. The freeze allows no new Decision Log entry for a guess made during the
run. These three guesses sit here instead.

- Setext headings are not titles. Such a slide lists by number. From M1.
- "Reads no PDF bytes" is proved by the descriptor's offset staying 0 and by the wire carrying no file bytes. From M3.
- Markdown a program sent shows alt text for every PDF. The Decision Log entry for M2 covers only the path where the
  user opened the document.
