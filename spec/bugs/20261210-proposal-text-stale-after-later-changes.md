# Four proposals still state hand checks and behavior that later work changed

**Status:** open
**Found:** 2026-12-10, while writing hand-check guides

## Observed

The hand-check guides are built from the proposals' checks and As built blocks. Four proposals hold lines that later
work made untrue or left unmarked. A guide built from them asks for a check that a test now makes, or that cannot be
made at all. Each line below was read against the code and the tests on 2026-12-10. No test was run.

### UTERM-005: applet detach has no "Changed by the user" marker

`UTERM-005-browser-applet.md` is implemented. It describes detach and reattach as built:

- Lines 377-378: "`detach`, `reattach`, and `close`. uniterm sends these lifecycle events". Lines 390-391: "On detach
  the browser pauses media, per ADR-05."
- Lines 405-406: "On detach, the browser pauses and suspends media playback in every tab and holds back JavaScript
  alerts". Lines 421-422 give the rationale.
- Lines 953-954, an M6 check: "Detach suspends media and holds alerts until reattach."
- Lines 1088-1099, M6 As built: "Detach and reattach. Detach pauses media and then suspends it in every tab."
- Line 1103, left to the user: "Sound that stops on detach and stays stopped."
- Lines 158, 264-266, 272, 886-887, 938, and 1001-1002 speak of a detached pane too.

The user retired both events on 2026-11-27. ADR-05's amendment of that date removes them, and
`20261126-host-never-sends-detach-or-reattach.md` records that the browser "no longer pauses media or holds loads and
dialogs for a detached pane". That fix note says "The implemented proposals are frozen and keep their wording." So the
wording stays, and that is right.

What is missing is the marker. UTERM-005 has no "Changed by the user on 2026-11-27; see Decision Log." line and no
Decision Log entry for that date. It has a "Changed by the user" entry for 2026-11-29 and a supersession entry for
2026-12-06. Line 1103 is the line that costs something: it is a hand check nobody can run, since nothing detaches a
pane.

### UTERM-026: two hand checks that UI tests now make

`UTERM-026-screen-control.md` is accepted, and its M5 has not started.

- Lines 638-639, an M5 check: "A controller zoom that lands while a real sheet is up on its window applies, and after
  the user answers the sheet the keyboard is in the zoomed pane". Line 460, M1 As built, lists the same check as a hand
  check that M5 holds. `PaneTreeUITests/testAControllerZoomThatLandsUnderASheetGivesTheZoomedPaneTheKeyboard`
  (`UITests/PaneTreeUITests.swift:124`) raises a real close-question sheet, lands the zoom under it, answers it, and
  types into the zoomed pane. Its own limit: "It cannot prove the order of the sheet's end and the close."
- Lines 652-653, an M5 check, and lines 592-593, the same M4 check: "The user pops a rendered Markdown viewer out
  through the menu and sees its page, scroll position, and keyboard focus intact". Lines 625-627, M4 As built: "They
  drive a terminal pane, so the rendered Markdown viewer stays the user's check above."
  `WindowsUITests/testPopOutPaneKeepsARenderedMarkdownPageItsScrollAndItsKeyboard`
  (`UITests/WindowsUITests.swift:100`) pops a rendered Markdown page out through the View menu. It checks the page, a
  heading's offset, the focus mark, and a Space key. Its own limit: "It cannot prove that the page's process was kept".

Both tests came in "Add UI tests for the hand-check reviews and the checks a test can read". The proposal names
neither.

### UTERM-054: a test minimizes a window and drives a program's capture

`UTERM-054-screenshot-a-pane-or-tab.md` is implemented.

- Lines 706-707, M1 As built: "A test cannot minimize a window. ... the unit tests cover the refusal and the UI tests
  cover nothing of it."
- Line 876, M4 As built: "A test cannot minimize a window, so the applet tests prove only that the states are not
  refused." Lines 900-901: "So is a minimized window, which no test can make."
- Lines 1004-1005, M5 As built: "No UI test drives a program's capture".
- Lines 1217-1218, a Decision Log entry: "a minimized window, which no test can make".

`ScriptRunUITests/testAScriptCapturesItsTerminalInAMinimizedWindowAndAViewerIsRefused`
(`UITests/ScriptRunUITests.swift:286`) clicks the window's minimize button. Its script then captures a text viewer
pane until the capture is refused, and captures its own terminal tab. So a test can minimize a window, and a UI test
drives a program's capture. The test covers a terminal and a text viewer only. Its own limit: it "cannot catch a
viewer capture that succeeds for a moment after the window has minimized". It failed once in a full run and passed
alone, by `spec/reports/20261208-uterm-068-m1-m4-browser-content-blocking.md:228`.

### UTERM-054: "the user's own colors and fonts"

Line 900, M4 As built: "A screenshot of a terminal in the real app, with the user's own colors and fonts, is left
to the user." The user has no such setting. `TerminalConfig.make(palette:)` in
`Packages/UnitermKit/Sources/TerminalSurface/TerminalConfig.swift:83-122` builds the whole terminal config from the
Light or Dark palette. Its allow list at lines 19-25 holds no font key. ADR-04 says uniterm does not load the user's
Ghostty config, and names fonts as a setting that does not exist yet. The user's only choices are Light or Dark, and a
text size step. A hand check that asks for "your own colors and fonts" asks for nothing a tester can set.

### UTERM-062: one hand check worded two ways

`UTERM-062-viewer-tabs.md` is accepted. M2 names the memory-pressure hand check twice, and the third part differs:

- Lines 573-575, the check: "Whether the system reports the return to normal, how long a warning lasts, and whether
  resumed loads bring the warning straight back stay a hand check left to the user".
- Lines 615-617, As built: "Whether the system reports the return to normal, how long a warning lasts, and whether the
  warning arrives before swapping slows the terminals stay a hand check left to the user."

A guide cannot tell whether the tester watches for a warning that comes straight back, for slow terminals, or both.

## Cause

Each line was true when written. The detach events were retired after UTERM-005 shipped. The three UI tests were added
on 2026-12-06, after the As built blocks that call their checks hand checks. The font wording was never true of a
setting. UTERM-062's check was reworded through its Decision Log, at lines 1062-1063, and the As built block was
written apart from it.

## Repro

Read each cited line beside the test or the code named with it. For the three UI tests, `rg -n 'func <test name>'
UITests` finds each one.

## Fix

The freeze rule decides what each line may get. UTERM-005 and UTERM-054 are implemented, so only the listed edits
are allowed. UTERM-026 and UTERM-062 are accepted and can be edited.

- UTERM-005: add "Changed by the user on 2026-11-27; see Decision Log." where detach is decided, at lines 377-378 and
  405-406, with a Decision Log entry of that date that says "Changed by the user" and cites ADR-05's amendment. The
  entry records the user's own decision, so only the user's word puts it there. Line 1103's detach check is retired
  with it.
- UTERM-026: name the two tests in M1's and M4's As built, each with its stated limit. Whether the two M5 bullets are
  then retired is the user's call, as it was for the three-displays check on 2026-12-07.
- UTERM-054, minimize and capture: lines 706-707, 876, 900-901, and 1004-1005 are As built, so each takes a correction
  of fact that names the test and its limits. The Decision Log entry at 1217-1218 stays as written. A browser, a map,
  and the other viewers in a minimized window are still unproved in the real app.
- UTERM-054, fonts: a correction of fact at line 900. The check that is left is a screenshot of a terminal in the
  real app, in Light and in Dark.
- UTERM-062: one design call. The user says which third part stands, or that both do. Then both places say the same.

The hand-check bundle should be regenerated after these land, so it drops the checks that are now tests.
