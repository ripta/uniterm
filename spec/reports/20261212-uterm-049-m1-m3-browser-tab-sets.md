# UTERM-049 M1-M3: save and open browser tab sets

Date: 2026-12-12. A `/work-queue next 3` run, row 3 of 3. The run state is in
[the first row's report](20261212-uterm-006-m5-exec-driver-reads.md).

The row adds tab-set files to the browser: Save Tabs As in three formats, opening tab files back into a pane, then a
program's save and open.

Check scope for each milestone: `make fmt`, `make lint`, `make check`, the full `caffeinate -dimsu make test-package`,
the UI test build, and the UI classes the plan names for the milestone.

The UI runner could not start at any point in the row before this one. Each attempt reported "Timed out while enabling
automation mode" after 61 seconds. The row tries its UI classes again at each milestone.

The runner started again at 11:39, after the user re-authorized it.

## M1: save tabs in three formats

Commit: "Save a browser pane's tabs as a tab set, a URI list, or bookmarks".

Save Tabs As writes the pane's tabs as a uniterm tab set, a `.uris` list, or a bookmark HTML file. The codec is pure
and lives in `BrowserModel`. The save panel request that returns a content type moved to AppletKit, and the map viewer
uses it too. `App/Info.plist` exports `dev.uniterm.tabs` and `dev.uniterm.bookmarks-html`, and imports
`dev.uniterm.uri-list`.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- `caffeinate -dimsu make test-package`: 7,198 tests, 0 failures, before the review fixes.
- After the review fixes: `BrowserModelTests`, `AppletCatalogTests`, and `BrowserTabSaveTests`, 265 tests, 0 failures.
  The fixes changed comments, the proposal, and two retired tests, so the full suite did not run again.
- UI test build: succeeded.
- `BrowserUITests`: 17 tests, all passed, at 11:39. The run held six classes owed from the row before, on the same
  tree. No crash report is newer than the run.
- `proposals.py check`: nothing on UTERM-049. `proposals.py freeze`: clean for this row.

### Screenshot

`browser-save-tabs-panel`, viewed. It is the system's save panel, as a sheet on the window. File Format reads
"uniterm Tab Set", the name is `Tabs.uniterm-tabs`, and the message reads "Save the tabs of this browser pane".

### Best guesses

- The selected tab's key is `selected`, an index from zero. It rests on M2's check wording. The v1 shape is
  top-level `type`, `version`, `selected`, `tabs`, and entries with optional `url` and `title`.
- The bookmark format is an exported type, `dev.uniterm.bookmarks-html`, that conforms to `public.html` and claims no
  extension. The save writes `.html` itself. If wrong, a `.html` file could resolve to it; a plist test pins that it
  claims no tag.
- `dev.uniterm.uri-list` is imported in M1, not M2, since the save panel needs the type. It conforms to
  `public.plain-text`, which no applet claims.
- The panel starts in the browser's downloads folder, since a browser pane has no current directory.
- A pane closed during the write still gets its outcome, in the window's status bar. This goes past the map viewer's
  save, which drops it. The M1 check is amended to say so.

### Review findings

- M1 `DONE` with the screenshot check unmet: dismissed. The UI class ran and passed after the review started. The
  Safari and Firefox import is left to the user, as the plan says.
- The check claimed the map viewer's save still alerts after a close: fixed, by amending the check.
- The keys `tabs` and `title` were recorded nowhere: fixed, in the Decision Log.
- `testTheTabSetVersionAndTagAreTheFormatsOwn` could not fail on its regression: retired. The golden test pins both.
- `testAnHTMLFileStillResolvesToTheSystemsHTMLType` read this machine's Launch Services database: retired. The
  plist test owns the contract.
- Four comment and As built format findings: fixed.
- Trace, a notice lost when the window closes during the write: confirmed by trace, not reproduced. Filed, not fixed.
- ADR check: no confirmed conflict. One plausible point is under "Left to the user".

### Bugs found

- A map save that fails after its pane closed says nothing. Filed as
  `spec/bugs/20261212-a-map-save-that-fails-after-its-pane-closed-says-nothing.md`.
- A tab save that ends after its window closed says nothing. Filed as
  `spec/bugs/20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing.md`. The proposal's check, As built
  block, and Decision Log say the outcome is dropped in that case.

Both need the same design call: where a save's outcome shows once its pane or window is gone.

### Left to the user

- The bookmark file imports into Safari and Firefox with its titles.
- The tab-set file carries `"version": 1`. The External Versions rule keeps external versions at 0. The proposal's
  2026-11-27 entry says this file's version is not an external one, so the run left it.
- `.uniterm-tabs` files open in the data viewer until M2, since the type conforms to `public.json`.

### ADR candidates

None.

### Lookahead

The M2 plan was written during this review. It wrote nothing. Its ambiguities go to M2 as best guesses. It raised one
risk for the user: with no tab ceiling, a 32 MiB file of empty entries could make about 10 million tabs.
