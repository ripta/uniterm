# Focus may leave a new browser pane after its first address loads

**Status:** open, not confirmed
**Triaged:** 2026-12-29 (not reproducible on three more paths; see investigation notes)
**Estimate:** unknown until reproduced.

## Observed

In a hand check on 2026-11-28, a tester split a terminal pane, opened a browser pane on the right, pressed Cmd-L, typed
`https://very.badssl.com/`, and pressed Return. The page loaded. The next Cmd-L did nothing, and a second Cmd-L
reached the address bar. The tester could not make it happen again later in the same session.

The tester's screenshot, taken after the page loaded, shows the blue focus border on the left terminal pane, not on
the browser pane. Open Location is a browser command (`BrowserCommands.swift`), so a Cmd-L with a terminal pane
focused has nothing to act on. That explains the dead key press if focus had moved. It does not explain why focus left
the browser pane.

## Not known

Whether the tester clicked the terminal pane between the load and the screenshot. Whether the first load in a new
browser pane moves focus, or only this site does. A UI test that opens a browser pane beside a terminal, loads an
address, and reads which pane holds focus would settle it.

## Investigation Notes

Triage run, 2026-11-28.

- A temporary UI test opened a terminal, opened a browser pane beside it from the launcher, typed a loopback
  address with Cmd-L, and waited for the fixture server to see the request. It waited 4 seconds more. The browser
  pane (`pane-2`) still held focus and the terminal pane (`pane-1`) did not. A Cmd-L then reached the address bar on
  the first press. The test passed. The probe was removed afterwards.
- This covers a plain HTTP page on loopback. It does not cover `https://very.badssl.com/`, which needs the network
  and may load an error page. Whether a certificate or load-failure path moves focus is still unknown.
- Code read: a typed load ends with `makeFirstResponder(target.webView)` in `BrowserApplet.beginTypedLoad`. Nothing
  in `Packages/UnitermKit/Sources/BrowserApplet` moves focus to another pane on load completion. The remaining paths
  that touch focus are tab selection and removal, dialog sync, and web view replacement after a content process loss
  (`tab(_:didLoseContentWithFocus:recovering:)`). Each restores focus to the browser only when it had it.
- The frontmost log showed another app (WezTerm) activating during the run. A stray click or app switch in the
  tester's session is a plausible cause, as the report already suspects.
- Next step if it recurs: repeat the probe against a page that fails a certificate check, or a page whose content
  process ends, and read which pane holds focus.

Triage run, 2026-12-29.

- A temporary UI probe in `BrowserPageUITests` ran three cases in the VM, each with a browser pane opened beside the
  terminal from the launcher and an address typed with Cmd-L. Each case waited 4 seconds after the load settled. In
  each, the browser pane (`pane-2`) held focus, the terminal pane (`pane-1`) did not, and the first Cmd-L took typed
  text in the address bar. All three passed. The probe was removed afterwards.
- The first case loaded a loopback server with a self-signed certificate and waited for the certificate message.
- The second case loaded a loopback page, ended its content process through the debug hook, and waited for "This page
  stopped".
- The third case loaded `https://very.badssl.com/` itself, over the VM's network. The page loaded with no error page.
- This covers the two paths the last run named as next steps, and the reported site. It ran once per case, in the VM,
  with nothing else taking the keyboard. It does not cover a click or an app switch in the tester's session, which
  stays the most plausible cause.
- Next step if it recurs: read the frontmost record and the focus report at the moment the key press is lost, before
  anything else is pressed.
