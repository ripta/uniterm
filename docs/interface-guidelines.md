# Interface Guidelines

These guidelines say what the standard thing is in uniterm's interface: which key an action gets, how a control
behaves, and which shared piece an applet uses. ADR-17 says the same thing is the same everywhere. This page says
what that one thing is.

They cover uniterm and its built-in applets. Read them before adding or changing a command, a key, or a control.

## Standard Keys

When an Apple app has the same action, use its title and its key. Preview is the reference for viewing. Apple Maps is
the reference for the map.

| Action | Key |
|--------|-----|
| Actual Size | Cmd-0 |
| Zoom to Fit | Cmd-9 |
| Zoom In | Cmd-Plus |
| Zoom Out | Cmd-Minus |
| Reload | Cmd-R |
| Default Zoom, in the map | Cmd-0 |

A map has no actual size. In the map, Cmd-0 is Default Zoom, as in Apple Maps. Zoom to Fit Pins is the map's Zoom to
Fit, and takes Cmd-9.

- An action keeps its key in every applet that has it. A key means one action across applets.
- An applet may add words to a title that say what the action applies to, such as "Reload Folder". The key stays.
- An applet that has no such action leaves the key unused. It does not give the key to a different action.
- An applet that needs one of these keys for something else is a change to shortcut ownership. That needs a
  proposal.

## Keyboard Focus

A button takes keyboard focus like any macOS button. With keyboard navigation on, Tab reaches it and Space presses
it. Apple's Human Interface Guidelines ask that every control be reachable by keyboard.

A button may refuse focus in two cases. Its code comment says which one applies.

- The button sits beside content that holds the keyboard, such as a listing or a text field, and that content must
  keep it. The button's action is then also a menu command, so the keyboard still reaches it.
- A key typed at the pane must never press the button, because the press could do harm. The view shown while a
  pane waits for its directory is the example. Keys typed for a network folder must never run in the home folder.

A button that refuses focus and has no menu command locks out a keyboard user. Do not add one.

## Shared Pieces

An applet that needs something the app already has uses the shared one. It adds to it where its content needs more.

- Tabs use the shared tab bar, `AppletTabBar` in `AppletKit`.
- New Tab, Select Next Tab, Select Previous Tab, and Select Tab 1 to 9 come from the shared tab commands in
  `AppletKit/ViewerTabCommands.swift`. An applet does not declare its own copies.
- Find uses one find bar, with the titles Find…, Find Next, and Find Previous on Cmd-F, Cmd-G, and Shift-Cmd-G.
