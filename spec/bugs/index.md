# Bugs

| Bug | Description | Status |
|-----|-------------|--------|
| [20261101-status-bar-segment-leading-after-dark](20261101-status-bar-segment-leading-after-dark.md) | Status bar directory segment jumps to the leading edge after switching to Dark | fixed |
| [20261114-policy-file-newer-format-read-as-broken](20261114-policy-file-newer-format-read-as-broken.md) | A newer policy file that holds a boolean, null, or fraction is moved aside as broken | fixed |
| [20261114-second-ctrl-c-test-flaky-under-full-suite](20261114-second-ctrl-c-test-flaky-under-full-suite.md) | The second-Ctrl-C test sometimes sees the first Ctrl-C end the script | fixed |
| [20261114-launcher-rows-short-of-filter-box-with-legacy-scroller](20261114-launcher-rows-short-of-filter-box-with-legacy-scroller.md) | The launcher's rows end 17 points short of the filter box while a legacy scroller shows | fixed |
| [20261115-loader-variables-reach-hardened-command-with-sip-off](20261115-loader-variables-reach-hardened-command-with-sip-off.md) | A loader variable reaches the hardened `uniterm` command on a Mac with SIP off | fixed |
| [20261115-sent-markdown-images-escape-sent-folder](20261115-sent-markdown-images-escape-sent-folder.md) | Images in Markdown a script sends resolve anywhere on the volume | fixed |
| [20261116-script-snapshot-reads-program-chosen-path](20261116-script-snapshot-reads-program-chosen-path.md) | The app copies any path a command names into a script snapshot, with uniterm's privacy grants | fixed |
| [20261116-pdf-form-fields-take-typed-text](20261116-pdf-form-fields-take-typed-text.md) | The text viewer's PDF body lets the user type into form fields | fixed |
| [20261116-unclaimed-command-key-reaches-terminal-program](20261116-unclaimed-command-key-reaches-terminal-program.md) | A Command key that no menu item takes reaches the terminal program, against the surface's own comment | fixed |
| [20261116-disconnected-source-badge-hides-live-controller](20261116-disconnected-source-badge-hides-live-controller.md) | A disconnected pane that a live controller acts from shows no control badge | fixed |
| [20261116-disconnected-driver-cannot-command-owned-members](20261116-disconnected-driver-cannot-command-owned-members.md) | A driver whose pane is disconnected cannot command the members it owns | fixed |
| [20261116-groupless-driver-clipboard-grant-has-no-revoke](20261116-groupless-driver-clipboard-grant-has-no-revoke.md) | A driver that owns no group keeps its clipboard grant until its run ends | fixed |
| [20261115-helper-sandbox-tests-fail-after-ui-test-build](20261115-helper-sandbox-tests-fail-after-ui-test-build.md) | The helper sandbox tests fail after a UI test build leaves test entitlements on the helpers | fixed |
| [20261117-stderr-line-split-across-reads-shows-as-two-lines](20261117-stderr-line-split-across-reads-shows-as-two-lines.md) | A driver's stderr line split across two reads shows as two status lines | fixed |
| [20261117-read-scope-compared-as-written-hides-real-paths](20261117-read-scope-compared-as-written-hides-real-paths.md) | A read scope written through a link hides every path from its own controller | fixed |
| [20261121-edited-map-past-size-bound-saves-but-cannot-reopen](20261121-edited-map-past-size-bound-saves-but-cannot-reopen.md) | An edited map past 32 MiB saves, but cannot be reopened | open |
| [20261121-terminal-tab-bar-ignores-control-badge](20261121-terminal-tab-bar-ignores-control-badge.md) | The terminal's tab bar ignores the control badge | fixed |
| [20261121-tab-bar-overflow-hides-tabs](20261121-tab-bar-overflow-hides-tabs.md) | Tabs past the tab bar's trailing edge cannot be seen or clicked | fixed |
| [20261121-revoked-controller-stays-on-badge](20261121-revoked-controller-stays-on-badge.md) | A revoked controller that keeps its connection open stays listed on the badge | fixed |
| [20261121-owner-end-withdraws-other-owners-launches](20261121-owner-end-withdraws-other-owners-launches.md) | An owner's end withdraws every launch waiting in its panes, whoever staged it | open |
| [20261121-held-requests-grow-without-bound](20261121-held-requests-grow-without-bound.md) | Calls held during a peer's full check grow without bound | not-reproducible |
| [20261121-ui-test-paste-replaces-the-real-clipboard](20261121-ui-test-paste-replaces-the-real-clipboard.md) | The UI tests' open-panel paste replaces the real clipboard and restores only its text | fixed |
| [20261122-approval-text-leaves-zero-width-scalars-raw](20261122-approval-text-leaves-zero-width-scalars-raw.md) | Launch approvals and controller names draw zero-width scalars raw | fixed |
| [20261122-bounded-status-text-keeps-line-separators](20261122-bounded-status-text-keeps-line-separators.md) | Bounded status text keeps U+2028 and U+2029 line breaks | fixed |
| [20261122-terminal-directory-check-blocks-main-thread](20261122-terminal-directory-check-blocks-main-thread.md) | An applet's current directory checks the file system on the main thread | fixed |
| [20261122-layout-save-runs-on-main-thread](20261122-layout-save-runs-on-main-thread.md) | The layout save encodes and writes every tab on the main thread | fixed |
| [20261122-layout-launch-read-runs-on-main-thread](20261122-layout-launch-read-runs-on-main-thread.md) | The launch reads and decodes the whole layout file on the main thread | fixed |
| [20261122-browser-describe-reencodes-tabs-on-main-thread](20261122-browser-describe-reencodes-tabs-on-main-thread.md) | The browser re-encodes every tab record on the main thread at each change | fixed |
| [20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread](20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread.md) | The browser's tab bar builds and updates one view per tab on the main thread | proposed |
| [20261122-optimized-build-crashes-compiler-in-status-queue](20261122-optimized-build-crashes-compiler-in-status-queue.md) | An optimized build of the package crashes the Swift compiler in StatusKit | fixed |
| [20261122-undo-reopen-decodes-pane-on-main-thread](20261122-undo-reopen-decodes-pane-on-main-thread.md) | Undo reopen of a closed pane decodes its description on the main thread | fixed |
| [20261122-save-tabs-defers-reply-after-write](20261122-save-tabs-defers-reply-after-write.md) | UTERM-049's `save-tabs` reply waits for a file write, against ADR-11 | fixed |
| [20261122-native-controller-refused-after-scriptwire-change](20261122-native-controller-refused-after-scriptwire-change.md) | A native controller is refused at hello after any ScriptWire change | proposed |
| [20261122-script-open-pane-leaves-first-tab-unowned](20261122-script-open-pane-leaves-first-tab-unowned.md) | A pane a script opens with open-pane leaves its first tab unowned | fixed |
| [20261122-uterm-028-says-no-exec-capable-applet-ships](20261122-uterm-028-says-no-exec-capable-applet-ships.md) | UTERM-028 says no exec-capable applet ships, but two do | fixed |
| [20261122-capture-bypasses-image-viewer-read-scope](20261122-capture-bypasses-image-viewer-read-scope.md) | A program's pane capture can show an image the program may not read | fixed |
| [20261122-tests-leak-preference-files](20261122-tests-leak-preference-files.md) | Tests leave tens of thousands of preference files in ~/Library/Preferences | fixed |
| [20261122-package-snapshot-opens-program-chosen-folder](20261122-package-snapshot-opens-program-chosen-folder.md) | The app opens a package folder the command names, with uniterm's privacy grants | fixed |
| [20261122-rusage-units-comment-claims-safe-failure](20261122-rusage-units-comment-claims-safe-failure.md) | The usage reader claims a units change fails safe, but it would signal idle unused processes | fixed |
| [20261122-declared-file-watchdog-may-signal-reused-pid](20261122-declared-file-watchdog-may-signal-reused-pid.md) | The declared-file test watchdog may signal a process id that was already reused | fixed |
| [20261122-picked-file-start-directory-stat-on-main-thread](20261122-picked-file-start-directory-stat-on-main-thread.md) | A viewer stats a picked or dropped file on the main thread | fixed |
| [20261122-quit-skips-unsaved-work-when-nothing-runs](20261122-quit-skips-unsaved-work-when-nothing-runs.md) | Quitting loses unsaved work when nothing is running | fixed |
| [20261122-map-save-reads-file-on-main-thread](20261122-map-save-reads-file-on-main-thread.md) | Saving a map reads its file on the main thread | fixed |
| [20261122-closing-pane-on-dead-mount-may-join-io-thread](20261122-closing-pane-on-dead-mount-may-join-io-thread.md) | Closing a pane whose shell is stuck on a dead mount may freeze the app | not-reproducible |
| [20261122-terminal-tab-changes-walk-every-tab](20261122-terminal-tab-changes-walk-every-tab.md) | A terminal pane walks every tab at each title change and tab switch | fixed |
| [20261122-palette-rebuild-walks-every-tab](20261122-palette-rebuild-walks-every-tab.md) | The palette rebuilds and filters every tab of every pane while it shows | fixed |
| [20261122-tab-close-button-may-close-a-shifted-tab](20261122-tab-close-button-may-close-a-shifted-tab.md) | A tab's close button may close a neighboring tab after the tabs shift | fixed |
| [20261122-browser-close-encodes-every-tab-history-on-main-thread](20261122-browser-close-encodes-every-tab-history-on-main-thread.md) | Closing a browser pane encodes every tab's history on the main thread | fixed |
| [20261122-map-describe-encodes-document-at-every-save](20261122-map-describe-encodes-document-at-every-save.md) | A map pane encodes its undo part at every save and change check | fixed |
| [20261122-terminal-describe-encodes-every-tab-at-each-change](20261122-terminal-describe-encodes-every-tab-at-each-change.md) | The terminal encodes every tab and closed tab on the main thread at each change | fixed |
| [20261122-questions-bar-disagrees-with-the-shared-hide-rule](20261122-questions-bar-disagrees-with-the-shared-hide-rule.md) | The questions applet's tab bar disagrees with UTERM-041's shared hide rule | fixed |
| [20261122-exec-browser-read-result-burst-ends-driver](20261122-exec-browser-read-result-burst-ends-driver.md) | A driver that sends its browser reads in a burst is ended | fixed |
| [20261123-map-saved-through-a-symlink-stays-dirty](20261123-map-saved-through-a-symlink-stays-dirty.md) | A map saved through a symlink stays unsaved | fixed |
| [20261123-map-file-change-reads-file-on-main-thread](20261123-map-file-change-reads-file-on-main-thread.md) | A map's file-change check reads the whole file on the main thread | fixed |
| [20261123-package-admission-read-has-no-bound](20261123-package-admission-read-has-no-bound.md) | A controller package read that never returns leaves its admission pending forever | fixed |
| [20261123-script-tab-numbers-keep-closed-tabs](20261123-script-tab-numbers-keep-closed-tabs.md) | A window's script tab numbers keep an entry for every tab ever seen | fixed |
| [20261126-detached-image-zoom-wait-never-settles](20261126-detached-image-zoom-wait-never-settles.md) | A program's zoom wait on a detached image pane never settles until the pane comes back | fixed |
| [20261126-memory-warning-stops-sorting-in-open-data-panes](20261126-memory-warning-stops-sorting-in-open-data-panes.md) | A memory-pressure warning stops sorting in every data pane already open | fixed |
| [20261126-file-menu-shows-two-open-items-for-viewers](20261126-file-menu-shows-two-open-items-for-viewers.md) | The File menu shows two items titled "Open…" while a viewer is focused | fixed |
| [20261126-palette-filter-rows-read-empty-kind](20261126-palette-filter-rows-read-empty-kind.md) | VoiceOver reads a palette filter row's kind as empty | fixed |
| [20261126-palette-command-refused-after-refresh-is-silent](20261126-palette-command-refused-after-refresh-is-silent.md) | A palette command that becomes unavailable after the list was built does nothing, silently | fixed |
| [20261126-image-zoom-wait-hangs-when-every-tile-is-refused](20261126-image-zoom-wait-hangs-when-every-tile-is-refused.md) | A program's zoom wait hangs when the budget refuses every tile it needs | fixed |
| [20261126-host-never-sends-detach-or-reattach](20261126-host-never-sends-detach-or-reattach.md) | The host never sends an applet detach or reattach, so audio and alerts never pause off screen | fixed |
| [20261126-failed-pane-open-drops-the-old-source](20261126-failed-pane-open-drops-the-old-source.md) | A failed Open in This Pane drops the pane's old file instead of keeping it | fixed |
| [20261126-iso-gain-map-images-show-as-sdr](20261126-iso-gain-map-images-show-as-sdr.md) | An image with an ISO 21496-1 gain map shows as SDR in the image viewer | fixed |
| [20261126-unanswered-reviews-fill-connection-slots](20261126-unanswered-reviews-fill-connection-slots.md) | Unanswered reviews hold connection slots until every script is refused | rejected |
| [20261127-ci-kept-log-collected-twice-on-a-failed-shard](20261127-ci-kept-log-collected-twice-on-a-failed-shard.md) | A failed CI shard collects its kept log twice, and the second copy replaces the first | fixed |
| [20261127-exec-driver-cannot-name-its-pane-for-a-first-layout](20261127-exec-driver-cannot-name-its-pane-for-a-first-layout.md) | An exec driver cannot make its first layout, since nothing tells it its pane's number | fixed |
| [20261127-chosen-open-check-misses-full-load-failures](20261127-chosen-open-check-misses-full-load-failures.md) | A file that passes the open check but fails its full load still replaces the pane's old file | fixed |
| [20261127-image-load-messages-say-image-twice](20261127-image-load-messages-say-image-twice.md) | The image viewer's load messages say "image" twice | fixed |
| [20261127-input-records-lost-to-log-quarantine](20261127-input-records-lost-to-log-quarantine.md) | The unified log can drop every input record of a UI test iteration, and the kept log shows no sign of it | fixed |
| [20261127-reaper-log-test-reads-no-entries-in-some-full-runs](20261127-reaper-log-test-reads-no-entries-in-some-full-runs.md) | The reaper's log test reads no log entries in some full package runs | fixed |
| [20261127-terminal-test-exits-silently-under-make-select](20261127-terminal-test-exits-silently-under-make-select.md) | A terminal test ends the test process with no result under `make test-package-select` | fixed |
| [20261127-ui-test-run-fails-in-a-fresh-checkout](20261127-ui-test-run-fails-in-a-fresh-checkout.md) | A local UI test run fails at once in a checkout with no test build folder | fixed |
| [20261127-closing-a-terminal-whose-shell-is-stopped-may-hang-the-app](20261127-closing-a-terminal-whose-shell-is-stopped-may-hang-the-app.md) | Closing a terminal whose shell is stopped may block the main thread until the shell continues | fixed |
| [20261127-terminal-engine-changes-the-apps-own-environment](20261127-terminal-engine-changes-the-apps-own-environment.md) | Starting the terminal engine edits the whole process's environment, which leaks between tests | fixed |
| [20261127-post-status-at-producer-limit-says-no-window](20261127-post-status-at-producer-limit-says-no-window.md) | `post-status` at the producer limit is refused as "uniterm has no window to show the message" | fixed |
| [20261127-pending-request-line-shows-unmarked-self-reported-name](20261127-pending-request-line-shows-unmarked-self-reported-name.md) | A "Pending request:" line can show a program's self-reported name with no unverified marker | fixed |
| [20261128-setuid-programs-cannot-find-xterm-ghostty](20261128-setuid-programs-cannot-find-xterm-ghostty.md) | A setuid program such as `top` cannot find the `xterm-ghostty` terminfo entry | wont-fix |
| [20261128-browser-focus-lost-after-first-address-load](20261128-browser-focus-lost-after-first-address-load.md) | Focus may leave a new browser pane after its first address loads | open, not confirmed |
| [20261128-undo-remap-stops-matching-while-retitled](20261128-undo-remap-stops-matching-while-retitled.md) | An App Shortcuts remap of Undo stops working while a text field is being edited | fixed |
| [20261128-download-linked-file-saves-nothing](20261128-download-linked-file-saves-nothing.md) | Download Linked File in a browser page's context menu saves nothing | fixed |
| [20261128-pending-request-buttons-fall-off-screen](20261128-pending-request-buttons-fall-off-screen.md) | The Controllers window's detail has the same unbounded shape the Pending Requests panel had | fixed |
| [20261128-map-cluster-fit-not-saved](20261128-map-cluster-fit-not-saved.md) | A map fitted to a clicked cluster is never saved, and leaves a stale gesture mark | fixed |
| [20261128-placeholder-pane-ignores-clicks](20261128-placeholder-pane-ignores-clicks.md) | A click on a placeholder pane leaves the keyboard in another pane | fixed |
| [20261128-open-history-misses-a-pane-close](20261128-open-history-misses-a-pane-close.md) | An open message history keeps a closed pane marked open | fixed |
| [20261128-split-down-nudges-the-neighbor-pane](20261128-split-down-nudges-the-neighbor-pane.md) | Splitting a pane moves its untouched neighbor by a few points | fixed |
| [20261128-controllers-detail-has-no-height-bound](20261128-controllers-detail-has-no-height-bound.md) | A long entry may push the Controllers window's Revoke button off the screen | fixed |
| [20261129-scrubbed-environment-test-crashes-with-an-extra-variable](20261129-scrubbed-environment-test-crashes-with-an-extra-variable.md) | The scrubbed-environment terminal test crashes when the run's environment holds a variable it scrubs | fixed |
| [20261129-history-cursor-lost-on-a-status-change](20261129-history-cursor-lost-on-a-status-change.md) | An open message history loses its row cursor whenever the status changes | fixed |
| [20261129-superseded-discard-question-still-shows](20261129-superseded-discard-question-still-shows.md) | A map's superseded discard question still shows before the current one | fixed |
| [20261129-unresolved-host-clears-the-address-bar](20261129-unresolved-host-clears-the-address-bar.md) | A typed address whose host does not resolve disappears from the address bar | fixed |
| [20261129-controller-commands-have-no-bound-across-calls](20261129-controller-commands-have-no-bound-across-calls.md) | A controller's commands have no bound across calls | fixed |
| [20261129-damaged-image-data-shows-as-black](20261129-damaged-image-data-shows-as-black.md) | A PNG with damaged pixel data shows as a black image with no warning | fixed |
| [20261129-stopped-page-reload-test-fails-in-a-full-class-run](20261129-stopped-page-reload-test-fails-in-a-full-class-run.md) | The stopped-page reload test fails once in a full `BrowserPageUITests` run | open, not confirmed |
| [20261130-session-allowance-skips-the-large-batch-question](20261130-session-allowance-skips-the-large-batch-question.md) | A session's open allowance skips the large-batch question as if the user had approved the count | fixed |
| [20261130-external-declared-run-chrome-shows-unverified-name](20261130-external-declared-run-chrome-shows-unverified-name.md) | Pane chrome names a declared file started outside uniterm by its self-declared name, with no verified ID | fixed |
| [20261201-debugger-pause-at-connect-shows-inspector](20261201-debugger-pause-at-connect-shows-inspector.md) | A page that pauses at once can show the hidden inspector's window while it connects | fixed |
| [20261201-login-cookie-lost-on-quick-quit](20261201-login-cookie-lost-on-quick-quit.md) | A site's login can be lost when the user quits right after signing in | fixed |
| [20261204-inspector-connect-failure-test-fails-alone](20261204-inspector-connect-failure-test-fails-alone.md) | The inspector connect-failure test fails when it runs alone | fixed |
| [20261205-environment-test-crashes-ghostty-under-make](20261205-environment-test-crashes-ghostty-under-make.md) | The scrubbed environment test crashes the test process when a scrubbed variable was set at launch | fixed |
| [20261205-terminal-questions-outlive-their-tab](20261205-terminal-questions-outlive-their-tab.md) | The terminal's close-tabs and clipboard questions stay up after the tabs they ask about are gone | fixed |
| [20261205-close-tab-question-names-the-tab-twice](20261205-close-tab-question-names-the-tab-twice.md) | The terminal's close-tab question names the selected tab twice | fixed |
| [20261205-slide-alt-text-box-keeps-an-old-type-size](20261205-slide-alt-text-box-keeps-an-old-type-size.md) | A slide's alt-text box keeps the type size it was first measured at | fixed |
| [20261205-reopen-refused-in-a-window-that-fits-the-pane](20261205-reopen-refused-in-a-window-that-fits-the-pane.md) | Reopen Closed Pane is refused in a window that has room for the pane | fixed |
| [20261206-page-fullscreen-is-promised-and-never-enabled](20261206-page-fullscreen-is-promised-and-never-enabled.md) | The docs and the review text say a page may enter fullscreen, and no browser tab allows it | fixed |
| [20261206-suspended-driver-strip-cuts-its-sentence](20261206-suspended-driver-strip-cuts-its-sentence.md) | A suspended driver's strip cuts the sentence about page code in a narrow pane | fixed |
| [20261206-examples-say-uniterm-run-and-a-tab-has-no-such-command](20261206-examples-say-uniterm-run-and-a-tab-has-no-such-command.md) | The examples say to run `uniterm run` from a tab, and a tab's `PATH` does not hold the command | proposed |
| [20261206-accessibility-stalls-while-a-page-waits-in-a-dialog](20261206-accessibility-stalls-while-a-page-waits-in-a-dialog.md) | Accessibility queries stall while a browser page waits in its own dialog | fixed |
| [20261206-repl-shows-os-log-errors-before-its-prompt](20261206-repl-shows-os-log-errors-before-its-prompt.md) | A REPL pane shows macOS log errors before its first prompt | fixed |
| [20261206-adopted-restored-members-give-the-controller-no-tab](20261206-adopted-restored-members-give-the-controller-no-tab.md) | A restored terminal or browser pane that a controller adopts gives it no tab to command | proposed |
| [20261206-ev-sleep-returns-at-once-in-scripts](20261206-ev-sleep-returns-at-once-in-scripts.md) | `ev/sleep` in a script returns at once and drops the rest of its function | fixed |
| [20261207-package-test-window-closes-block-dispatch-workers](20261207-package-test-window-closes-block-dispatch-workers.md) | Window closes in the package tests leave dispatch workers blocked in AppKit's animation loop | open |
| [20261207-pane-elements-report-disabled-to-accessibility](20261207-pane-elements-report-disabled-to-accessibility.md) | Every element inside a pane may report Disabled to accessibility | open |
| [20261207-scroll-writes-cursor-keys-while-input-is-off](20261207-scroll-writes-cursor-keys-while-input-is-off.md) | Scrolling a terminal in the alternate screen writes cursor keys while its input is off | fixed |
| [20261207-palette-hotkey-hint-misses-a-live-remap](20261207-palette-hotkey-hint-misses-a-live-remap.md) | The palette's hotkey hint may stay stale when a remap changes while its window is key | open |
| [20261207-leading-braille-blank-lets-a-title-read-as-uniterm](20261207-leading-braille-blank-lets-a-title-read-as-uniterm.md) | A leading braille blank lets a pane title read as uniterm on the status bar | fixed |
| [20261207-empty-objects-say-has-no-rows](20261207-empty-objects-say-has-no-rows.md) | A JSON array of empty objects says it has no rows while the status bar counts them | fixed |
| [20261207-interrupted-repl-entries-leave-tasks-behind](20261207-interrupted-repl-entries-leave-tasks-behind.md) | An interrupted REPL entry leaves its fibers in Janet's task table | fixed |
| [20261207-ev-wait-in-an-imported-file-returns-at-once](20261207-ev-wait-in-an-imported-file-returns-at-once.md) | An `ev/` wait at the top of a file loaded by Janet's `import` still returns at once | fixed |
| [20261207-controller-click-opens-pop-ups-with-no-budget](20261207-controller-click-opens-pop-ups-with-no-budget.md) | A controller's click can open selected pop-up tabs and spend no budget | fixed |
| [20261207-palette-ui-test-open-tab-wait-proves-nothing](20261207-palette-ui-test-open-tab-wait-proves-nothing.md) | The palette UI tests' wait for a new tab's prompt may pass on the first tab's prompt | fixed |
| [20261207-terminal-restore-reads-scrollback-files-on-main-thread](20261207-terminal-restore-reads-scrollback-files-on-main-thread.md) | A restored terminal reads and deletes its scrollback files on the main thread | fixed |
| [20261208-pane-close-starts-a-thread-with-no-cap](20261208-pane-close-starts-a-thread-with-no-cap.md) | Each pane close starts its own thread, with no cap on how many run at once | fixed |
| [20261208-a-second-instance-brings-back-cleared-hsts-hosts](20261208-a-second-instance-brings-back-cleared-hsts-hosts.md) | A second running instance brings back the HTTPS-only hosts another instance cleared | fixed |
| [20261208-hsts-file-with-no-version-is-overwritten](20261208-hsts-file-with-no-version-is-overwritten.md) | An HSTS file with no version is overwritten, and version 0 reads as newer | fixed |
| [20261208-new-tab-and-restored-tab-can-run-different-shells](20261208-new-tab-and-restored-tab-can-run-different-shells.md) | A new tab and a restored tab can run different shells when uniterm is started from a terminal | fixed |
| [20261209-palette-go-tos-walk-every-tab-of-controlled-panes](20261209-palette-go-tos-walk-every-tab-of-controlled-panes.md) | Showing the palette on a controller's tab walks every tab of each pane the controller can act on | fixed |
| [20261209-ui-test-run-crashed-finder-and-the-frontmost-app](20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md) | A UI test run crashed Finder and the user's frontmost app when it ended | proposed |
| [20261209-testmanagerd-crashed-as-a-ui-run-ended](20261209-testmanagerd-crashed-as-a-ui-run-ended.md) | testmanagerd crashed as a local UI run ended | open, not confirmed |
| [20261210-download-image-saves-nothing](20261210-download-image-saves-nothing.md) | Download Image in a browser page's context menu may save nothing | fixed |
| [20261210-download-image-of-a-blob-or-data-image-is-untried](20261210-download-image-of-a-blob-or-data-image-is-untried.md) | Download Image on an image with a blob: or data: address is untried | open, not confirmed |
| [20261210-image-zoom-ceiling-not-checked-on-a-display-move](20261210-image-zoom-ceiling-not-checked-on-a-display-move.md) | An image zoomed to its ceiling passes it on a sharper display, and Zoom In then zooms out | fixed |
| [20261210-keypad-digits-reach-the-presenter-on-azerty](20261210-keypad-digits-reach-the-presenter-on-azerty.md) | The docs say typed numbers miss the presenter on AZERTY, and keypad digits reach it | fixed |
| [20261210-scripting-doc-limits-a-pdf-page-to-the-files-own-folder](20261210-scripting-doc-limits-a-pdf-page-to-the-files-own-folder.md) | The scripting doc says a PDF page shows only from the file's own folder, and one above it shows too | fixed |
| [20261210-tab-element-has-no-scroll-to-visible](20261210-tab-element-has-no-scroll-to-visible.md) | A tab's accessibility element cannot scroll the tab bar, against UTERM-053's settled decision | fixed |
| [20261210-quit-guard-comment-claims-every-quit-route](20261210-quit-guard-comment-claims-every-quit-route.md) | The quit guard's comment says every route to quit passes through it, which is not known for a logout | open |
| [20261210-proposal-text-stale-after-later-changes](20261210-proposal-text-stale-after-later-changes.md) | Four proposals still state hand checks and behavior that later work changed | fixed |
| [20261210-quit-writes-every-tabs-scrollback-on-main-thread](20261210-quit-writes-every-tabs-scrollback-on-main-thread.md) | Quitting writes every shell tab's scrollback on the main thread | open |
| [20261210-debugger-deadline-test-fails-in-a-full-package-run](20261210-debugger-deadline-test-fails-in-a-full-package-run.md) | The debugger's deadline test fails in a full package run, and passes alone | open, not confirmed |
| [20261211-prompt-click-writes-cursor-keys-while-input-is-off](20261211-prompt-click-writes-cursor-keys-while-input-is-off.md) | A click on a shell prompt may write cursor keys while the terminal's input is off | fixed |
| [20261211-task-table-can-name-a-collected-fiber](20261211-task-table-can-name-a-collected-fiber.md) | Janet's task table can name a fiber the collector has freed | fixed |
| [20261211-test-package-select-breaks-on-a-pipe-in-its-names](20261211-test-package-select-breaks-on-a-pipe-in-its-names.md) | `make test-package-select` exits 127 when its names hold a pipe | fixed |
| [20261211-a-failed-async-terminal-test-ends-the-whole-test-run](20261211-a-failed-async-terminal-test-ends-the-whole-test-run.md) | A failed async test in the terminal integration class ends `xctest` with status 75 and no summary | fixed |
| [20261211-a-failed-move-aside-past-the-read-bound-loses-a-carried-host](20261211-a-failed-move-aside-past-the-read-bound-loses-a-carried-host.md) | A failed move aside of a file past the read bound loses the host its save carried | fixed |
| [20261212-a-map-save-that-fails-after-its-pane-closed-says-nothing](20261212-a-map-save-that-fails-after-its-pane-closed-says-nothing.md) | A map save that fails after its pane closed says nothing | fixed |
| [20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing](20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing.md) | A tab save that ends after its window closed says nothing | fixed |
| [20261212-a-drivers-wait-save-fails-as-refused-when-its-run-ends](20261212-a-drivers-wait-save-fails-as-refused-when-its-run-ends.md) | A driver's wait-save fails as refused when its run ends | fixed |
| [20261212-the-webkit-record-of-a-deep-profile-differs-between-runs](20261212-the-webkit-record-of-a-deep-profile-differs-between-runs.md) | The WebKit record of a deep profile differs between runs of the same code | by-design |
| [20261212-a-map-save-as-that-ends-after-its-pane-closed-watches-a-stopped-tab](20261212-a-map-save-as-that-ends-after-its-pane-closed-watches-a-stopped-tab.md) | A map Save As that ends after its pane closed watches a stopped tab | fixed |
| [20261212-dont-save-does-not-stop-a-map-write-already-under-way](20261212-dont-save-does-not-stop-a-map-write-already-under-way.md) | Don't Save does not stop a map write already under way | fixed |
| [20261212-a-drivers-save-from-its-own-pane-may-outlive-its-run](20261212-a-drivers-save-from-its-own-pane-may-outlive-its-run.md) | A driver's save from its own pane may outlive its run | not-reproducible |
| [20261212-the-async-continue-after-failure-check-misreads-strings-and-async-calls](20261212-the-async-continue-after-failure-check-misreads-strings-and-async-calls.md) | The async continue-after-failure check misreads strings and `async` calls | fixed |
| [20261215-pause-page-group-check-looks-one-hop](20261215-pause-page-group-check-looks-one-hop.md) | A controller may pause a page whose pop-up chain still shares its page group | fixed |
| [20261216-repl-stuck-in-c-tests-interrupt-on-a-blocked-thread](20261216-repl-stuck-in-c-tests-interrupt-on-a-blocked-thread.md) | Two REPL stuck-in-C tests send the first interrupt on a blocked thread, not a started read | open, not confirmed |
| [20261217-a-timed-out-ui-step-keeps-running-its-tests](20261217-a-timed-out-ui-step-keeps-running-its-tests.md) | A UI test step stopped by its timeout keeps running its tests | open |
| [20261219-a-fast-program-draws-before-its-pane-is-sized](20261219-a-fast-program-draws-before-its-pane-is-sized.md) | A program that draws at once can draw on a grid its pane does not have | fixed |
| [20261219-many-open-pdfs-can-use-up-the-dispatch-threads](20261219-many-open-pdfs-can-use-up-the-dispatch-threads.md) | Opening many PDFs uses up the process's dispatch threads | fixed |
| [20261220-a-uniterm-crash-leaves-no-macos-crash-report](20261220-a-uniterm-crash-leaves-no-macos-crash-report.md) | A crash of uniterm ends with an ordinary exit status and leaves no macOS crash report | fixed |
| [20261220-the-raw-inspector-is-off-on-macos-27-3](20261220-the-raw-inspector-is-off-on-macos-27-3.md) | The raw inspector is off on macOS 27.3, since its WebKit dropped two commands the raw table admits | open |
| [20261220-a-console-watch-goes-silent-after-a-tab-switch](20261220-a-console-watch-goes-silent-after-a-tab-switch.md) | A program's console watch stops reporting after it selects another tab, and sends no event that says so | open |
| [20261220-the-users-first-scroll-on-a-new-pop-up-is-lost](20261220-the-users-first-scroll-on-a-new-pop-up-is-lost.md) | The user's first scroll on a newly opened pop-up may not reach the page (not confirmed) | open |
| [20261221-long-tab-titles-can-push-consent-text-out-of-view](20261221-long-tab-titles-can-push-consent-text-out-of-view.md) | Long tab titles can push the adopt request's buttons or the Give Group menu out of view | open |
| [20261222-a-program-that-keeps-editing-a-map-holds-a-close-or-a-quit-at-its-question](20261222-a-program-that-keeps-editing-a-map-holds-a-close-or-a-quit-at-its-question.md) | A program that keeps editing a map holds a close or a quit at its unsaved question | open |
| [20261222-open-with-lists-other-claimants-in-declaration-order](20261222-open-with-lists-other-claimants-in-declaration-order.md) | Open With lists the applets after the winner in declaration order, though the code's comment says by specificity and rank | open |
| [20261222-three-saves-to-one-path-at-once-can-fail-one-of-them](20261222-three-saves-to-one-path-at-once-can-fail-one-of-them.md) | A save can fail with "no such file" when several saves replace one path at the same moment | open |
| [20261222-a-string-question-lets-text-replacement-rewrite-what-is-typed](20261222-a-string-question-lets-text-replacement-rewrite-what-is-typed.md) | A `string` question's field lets text replacement rewrite what the user types | open |
