# Interface Guidelines

These guidelines say what the standard thing is in uniterm's interface: which key an action gets, how a control
behaves, and which shared piece an applet uses. ADR-17 says the same thing is the same everywhere. This page says
what that one thing is.

They cover uniterm and its built-in applets, on screen and in the interfaces programs use. Read them before adding or
changing a command, a key, a control, or anything a script or a program calls or receives.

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

- An action keeps its key in every applet that has it. A key means one action across applets. The one exception is
  where an applet's Apple reference gives the key another action, as Cmd-0 is in the map.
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

- A view whose read waits for its turn on a drive keeps its usual loading state. After half a second it also says
  which drive it waits for, with `ReadWaitNotice` in `AppletKit`. The words take no keyboard or click, VoiceOver hears
  them once, and they go with the wait.
- A reload, a save, or a Try Again that keeps the content on screen says `Waiting for "<drive>".` after half a second,
  with the same notice. It says that other files are still being read only when the wait is behind other reads.
  The words end once the drive has done its part, and while the applet asks the user something. The data viewer's Try
  Again is the exception. It reads and parses the file in one pass, so it has no point where the drive's part ends. Its
  words stay until the new rows pass the rows already held.
- An open that waits, or fails because a drive stopped answering, names the drive where uniterm knows it: the banner of
  files that wait, the status bar, the pane's opening words, the heading of the view that waits for a folder, and the
  failure message. The name is the one Finder shows, told from the mount table in memory, so no drive is asked for it.
  A name over 40 characters loses its middle. Where none is known, and on the startup disk, the words name no drive.
- A link can lead to a drive that the path does not show. That drive is known once a lookup or a read has reached it.
  So a viewer draws its opening words once more after half a second, with `OpeningRedraw` in `SourceAccess`. The view
  that waits for a folder asks again a few times, and when it comes into sight. The banner of a program's open follows
  the step the open is on.
- A line about something that went wrong while the content stays on screen, with a button, uses `NoticeBar` in
  `AppletKit`.
- Tabs use the shared tab bar, `AppletTabBar` in `AppletKit`.
- New Tab, Select Next Tab, Select Previous Tab, and Select Tab 1 to 9 come from the shared tab commands in
  `AppletKit/ViewerTabCommands.swift`. An applet does not declare its own copies.
- Find uses one find bar, with the titles Find…, Find Next, and Find Previous on Cmd-F, Cmd-G, and Shift-Cmd-G.
- A view whose folder or file could not be checked says so, gives the reason, and offers Try Again. It never shows the
  place as empty or gone. The button's action is also a Reload command in the View menu.
- A check that uniterm makes by itself never starts a program. It may say that the folder answers again, and the
  user's Run or Try Again then starts the program.
- A file that has no pane or tab yet, and takes more than half a second to look at, shows in a banner above the panes of
  the window that would take it. A file dropped on a viewer's pane, or picked there, is one of them. The banner names
  the file and offers Cancel, and one banner covers every file of the window. A file that could not be checked stays
  there with the reason, Try Again, and Dismiss. Try Again repeats the open that failed, as it was asked for.
- The banner has space of its own, so it hides nothing under it. It is read to VoiceOver once for the files that join
  it together, and never takes the keyboard focus by itself.
- The user has moved on from an open once a key was pressed, or the pane, field, or window with the keyboard is another
  one, since they asked. A pane that replaces its own view counts too. Answering a question that was shown does not.
- A file that opens late takes the focus only when the user has not moved on. So does a file that had to be read before
  its pane opened, however quickly it answered. Otherwise the first responder does not change, a tab joins without being
  selected, and a new window opens behind the key one, whose status bar names the file. Any other file that answers
  within half a second takes the focus as any open does.
- A late file's Open With chooser never comes up over a user who moved on, and neither does the question a file asks
  once it is read. Each waits in the banner behind a button. A question that follows the user's own Open With choice
  follows the same rule, counted from that choice.
- A program's open that waits shows in the banner with Cancel, too, and so does its command that names a path. A failed
  `open-file` call goes back to the program, with no Try Again in the banner. `uniterm open` and an allowed Launch
  Services sender have no call waiting, so their failures show in the banner with Try Again. An `open-file` call and a
  command are withdrawn when the program ends or loses its control.
- A question of a program's open never comes up over a user who moved on since the program asked. It waits in the banner
  behind a button, and an `open-file` call waits with it.
- One open asks one question at a time. A file that waited takes its pane before the next question comes up.
- A window too short for the banner and its panes grows while the banner shows, as far as the screen allows. It goes
  back after, keeping where the user moved it. A window the user resized is left as it is.

## Script and Program Interfaces

These cover what uniterm offers to scripts and programs: the Janet functions, the `uniterm` command, the messages a
controller or a driver sends and receives, and each applet's commands and events. `docs/scripting.md` is the
reference for authors. This section is for whoever adds to those interfaces.

- One thing has one word. A word the user sees on screen means the same thing in a script.
- A power is one kind of thing a program may do. A permission is the user's approval of a power. A capability is a
  feature a browser has. None of the three words stands in for another, on screen or in a message.
- A script and a driver use the same words for the same thing. A driver's message is not a second vocabulary.
- A place is named `window-id`, `pane-id`, or `tab-id` in every message, in both directions. The short forms
  `window`, `pane`, and `tab` are retired as keys for a place.
- A handle is a string. A caller keeps it and passes it back, and never reads meaning into it.
- An event is named in the past tense, for what happened: `clicked`, `shown`, `export-finished`.
- A capture names what it captures as `tab`, `pane`, or `full-page`. One that names nothing captures the tab.
- A command that waits takes its limit as `timeout-ms`.
- An error is a kind and a message, in the same shape from every call.
- Sibling commands in different applets take the same shape. Two applets that both open a file, wait on a handle, or
  read a kept result take the same arguments and answer the same way.
- Every function uniterm offers has a row in the function table of `docs/scripting.md`.
