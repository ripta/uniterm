# Scripting Conventions

A program that scripts uniterm names every place it acts on. It never leans on the user's focus or selection, and
uniterm never fills a target in for it. This page covers how a program names a place, how it finds one, and what an
alias is. The [Janet functions](#the-functions) it calls are in the `uniterm` module.

## Running the uniterm Command

A tab in a uniterm window already has the `uniterm` command. It runs against the uniterm that owns the tab.

A tab's `PATH` ends with the folder that holds that command. An installed `uniterm` earlier on `PATH` wins over the
tab's own. When that installed command is a link to another build, the app refuses it. The refusal names this app's own
command, which you can run instead.

A tab of a uniterm whose scripting failed to start has no listener to reach. The command there answers that no uniterm
is reachable.

A shell outside uniterm needs the command installed. Choose Install Command Line Tool in the app menu, and pick a
folder. uniterm links its own command there. When the folder is not one of the usual folders on `PATH`, uniterm names
the line to add to your shell's startup file. For `~/.local/bin`, add this line to `~/.zshrc` or `~/.bash_profile`:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

A tab whose shell has no integration, such as macOS's `/bin/bash` 3.2, starts with the command on its `PATH`. A
startup file that sets `PATH` outright drops it. Keep `$PATH` in the assignment, or install the command.

A process started in a tab keeps that tab's `UNITERM_SOCKET`. A tmux server is one. A server started in the tab of the
first uniterm to run names the well-known address. It keeps working across a restart, and reaches the next uniterm that
owns that address. A server started in the tab of any other uniterm names that uniterm's own socket. Its shells find no
uniterm once that one quits. Pass `--socket PATH` to reach another uniterm.

## Identities

A window, a pane, and a tab each have an identity. An identity is a string such as `"p:3f9a..."`. The first letter says
the kind of place: `w` for a window, `p` for a pane, and `t` for a tab.

- Treat an identity as opaque. Hold the text you were given and pass it back. Never build one, and never read a
  window or a pane out of a tab's identity.
- An identity names the same place until that place closes. uniterm never gives the identity of a closed place to
  another place, so a stale identity fails and never lands on a different pane or tab.
- An identity from an earlier launch of uniterm names nothing.

Every call that opens or fills a place answers with that place's identity. `open-pane` answers
`{:window-id ... :pane-id ... :tab-id ...}` for the new pane and its first tab. `open-tab`, `send`, a layout, and
`open-form` answer the same way for what they made or filled. A command to an applet answers as the applet's schema
says. The browser's `open` command answers with the new tab's `:tab-id`, `:pane-id`, and `:window-id`.

A reply or an event from an applet with tabs names the tab it is about. A viewer's reply to a command carries
`:tab-id`, `:pane-id`, and `:window-id`. The image viewer's `shown` event and the map viewer's `map-clicked` and
`pin-selected` events carry the same three keys. An exec driver reads them as strings. A program learns a tab's
identity from the call that made or found it, and sends it back with every later command.

A reply uses the keys `:window-id`, `:pane-id`, and `:tab-id`. The keys `:window`, `:pane`, and `:tab` are retired, and
no reply carries them.

## What a Call Takes

A call names its target. A call with no target, or one that names an old numeric form, is refused. Among pane-level
calls, `open-file` alone has an optional target.

- A pane-level call takes a pane identity. These are `open-pane`, `open-tab`, `open-file`, and `request-layout`, and an
  applet command that acts on the pane as a whole, such as the browser's `open`.
- `open-file` takes its pane identity as the optional `:pane`. Without it, the file opens by placement, in a new pane
  beside the program's own pane. That works only when the file's applet never takes a file in place. See
  [Opening a File](#opening-a-file) for where a program in no uniterm tab places it.
- A call on an applet with tabs takes a tab identity. This holds for `send-command` and `send`. A pane identity is
  refused for such an applet, and the refusal says to name a tab. Nothing falls back to the tab the user has selected.
  The text, image, map, and data viewers are such applets.
- A viewer's `open` command acts on a pane, so it takes a pane identity. A tab identity is refused, and the refusal says
  to name the pane.
- A call on an applet with one tab takes the pane identity or the tab identity.
- `list-panes` takes a window identity, which is the program's own window or the one it opened.
- `zoom-pane` and `unzoom-pane` take a pane identity.
- A call that acts on no pane, such as `post-status` and the clipboard calls, names no target.

A command that names a path is checked against the read scope before the applet gets it. When that takes more than half
a second, the path shows in the window's banner, where Cancel ends the call as `:refused`, with "The command was
cancelled."

A call that names a place that is not open gets the same error as one that names a place the program may not reach. The
two are never told apart, so a program cannot probe which places the user has open.

## Aliases

An alias is a keyword that stands in for an identity the program could not otherwise hold. It is fixed for the
program's lifetime. It is not a selector: it never depends on what the user focuses.

Every alias follows one naming convention. It is the keyword `:own-` and the kind of place it names. A later alias for
another kind of place takes the same spelling.

| Alias         | Names                                                                                         |
| ------------- | --------------------------------------------------------------------------------------------- |
| `:own-tab`    | The terminal tab the program runs in. It takes a tab call. A program with no source tab is refused it by name. |
| `:own-window` | The window of a program that runs in no uniterm tab. Only `open-pane` takes it, to open its first pane. |

The old struct forms `{:own-window true}`, `{:window 1 :pane 2}`, and `{:nearest :browser}` are retired. A program that
sends one is refused by name.

An exec driver, which the user runs in a pane, holds no alias. Its hello names its own pane by identity. See
[Exec drivers](#exec-drivers).

## Finding a Place

`find-tabs` and `find-panes` return identities. They search only places the program may act on, so every result is one
the program's next call may name.

```janet
(first (find-tabs {:applet :browser :owner :me :order :nearest}))
```

The query is a struct with these optional keys.

| Key       | Values                                      | Meaning                                                     |
| --------- | ------------------------------------------- | ----------------------------------------------------------- |
| `:applet` | A keyword such as `:browser`                | Only places of that applet type.                            |
| `:owner`  | `:me`, `:other`, or `:user`                 | Who owns the place: the caller, another program, or the user. |
| `:title`  | A non-empty string                          | Only places whose title holds the text. A title the program may not see never matches. |
| `:order`  | `:first`, the default, `:last`, or `:nearest` | The order of the results. `:nearest` measures from the program's own pane. |

The keys `:mine`, `:nearest`, and `:last` are retired. A query that uses one is refused by name, and the text says to
write `:owner :me`, `:order :nearest`, or `:order :last`.

A tab result is `{:window-id :pane-id :tab-id :applet :title :owner :selected}`. It names the tab and the pane that
holds it. A tab result is a tab in the program's tab scope. For a terminal, that is the tabs the program owns and the
tab it runs in. In a terminal, browser, or File Explorer pane that belongs to a group the program owns, the tabs the
program's group opened join its scope while the pane is remote-controlled. See
[Adopting a Restored Group](#adopting-a-restored-group).

A pane result is `{:window-id :pane-id :applet :title :owner :control}`. A pane is listed once, however many tabs it
holds. It is a pane the program may address at pane level: its own pane and the members of the groups it owns, while
they are remote-controlled. A pane result may hold no tab of the program's, so a program can still open a tab there or
lay out from it.

`:order :nearest` is refused by name for a program with no pane of its own, such as an external program. It orders by
`:first` or `:last` instead. A nearest order never picks a place when a later call arrives. The program gets
identities, then names them.

`list-panes` lists every pane of a window the program may address, with each pane's tabs and each tab's owner. A pane
whose applet reports a directory carries it under `:held-directory`, when the program's read scope holds that
directory. A pane whose directory lies outside the scope is still listed, with empty titles and no `:held-directory`,
since a title can name the folder. This holds for a terminal as for a viewer, and each tab is judged by its own
directory. A program with no read scope is told no pane's directory. A pane that reports no directory keeps its
titles. The path is as the applet holds it. It may be gone, unreachable, or from another machine whose shell reported
`localhost`, and nothing checks it before the reply. A script that needs a folder that exists checks it itself. The
reply has no `:directory` key. A script that still reads it gets nothing, and passing nothing to `open-pane` opens the
pane in the caller's directory.

Only two kinds of program hold a read scope: a controller whose run holds `path-read`, and a driver the user allowed
to read. The REPL pane holds none, and has no full scope of its own. Code typed there is told no pane's folder, and
no title of a pane that reports a folder or shows a user's file, which a terminal with a running shell does. Its
`find-panes` and `find-tabs` never match such a pane by `:title`. It still lists every pane it may address, with each
pane's applet, owner, control, and tabs.

A directory a call names is checked once, by a lookup helper, before anything opens. This holds for the `:directory` of
`open-pane`, `open-tab`, `open-window`, and each pane of a layout. A directory that is not a folder here is refused with
`bad-argument`. One that could not be checked is refused with `failed`, and the message gives the reason, such as a
drive that is not answering. Either way nothing opens. The refusal is not proof that the folder is gone, so only
`bad-argument` says that.

A call that names none starts the new pane or tab where its neighbour reports. The neighbour's directory is only a hint.
A new terminal pane appears at once and checks the hint before its shell starts. A folder that is gone starts the shell
in the home folder. A folder that does not answer leaves the pane waiting, with a Start in Home Folder button. A folder
that could not be checked leaves it waiting too, with the reason and a Try Again button. uniterm also checks a
waiting folder again by itself, such as when the pane gets the keyboard. A shell then starts. A terminal that runs a
program does not: it says that the folder answers again, and only Try Again runs the program. An `open-tab` checks the
hint before it opens the tab, so a folder on a drive that does not answer holds the call. The call ends as `failed` once
the folder cannot be checked, and its message names no folder. It is refused with "the tab did not open" when the new tab
cannot start, and it leaves no tab behind. A call that waits is withdrawn when the program ends or loses its authority.
A File Explorer pane is different. Its `open-tab` answers at once, and a tab that names no `:directory` checks its
neighbour's folder itself.

`list-windows` answers the program's own window first. Its record is `{:window-id :pane-id :control}`, with `:title`,
`:key`, and `:zoom` added while the program's pane is remote-controlled. A program whose pane is disconnected sees its
binding and nothing more, so it gets no title and no zoom. When the program has opened a window with `open-window`, a
second record follows. It is `{:window-id :opened true}`, with `:title` and `:zoom` under the same rule. A `:zoom` is
present only while a pane of that window is zoomed. It is `{:window-id :pane-id :origin}`, and the origin is `user`,
`this-run`, or `another-controller`.

## The Menu Bar Icon

A script file that declares `{:kind :menu-bar}` can put an icon in the macOS menu bar, beside the clock. It needs no pane
control. A program that talks to the socket directly, and a controller package, cannot use the menu bar yet.

```janet
(declare-permissions {:id "dev.example.watcher" :name "Build Watcher"}
  {:kind :menu-bar})

(uniterm/set-menu-bar-icon {:symbol "hammer.fill" :tint :red})
(uniterm/remove-menu-bar-icon)
```

- `set-menu-bar-icon` puts the icon up, or changes it in place. The `:symbol` is an SF Symbol name. The `:tint` is
  `:red`, `:orange`, `:yellow`, `:green`, `:blue`, or `:purple`. An omitted `:tint` means none, and an untinted icon
  follows the menu bar's own color. A symbol the running macOS lacks, and a tint that is not named, are refused.
- The icon's tooltip and accessibility label name the script by its kind and verified ID. A script that was started
  outside uniterm is named as external. The accessibility value names the tint.
- The icon leaves at once when the run ends, the user revokes it, or its source window closes. A restored layout never
  brings it back.
- A source holds at most 3 icons, and uniterm holds at most 10. A call past either is refused, and the error names the
  limit. A held put-up counts from the call.
- Putting an icon up and each change spend one turn from the source's own bucket of 6 turns, which refills one every 10
  seconds. A change past the budget succeeds and waits. The icon then shows its newest state at the next refill.
  `remove-menu-bar-icon` spends nothing and cancels a waiting put-up.
- When macOS hides the icon, such as in a crowded menu bar, uniterm posts a status line that names the script.

## The Menu Bar Drop-Down

The icon opens a drop-down. uniterm draws a header that names the script at the top and a "Revoke" line at the bottom.
The script cannot style or remove either one. The script sets everything between them.

The file declares only what can be clicked, as `:commands` under `:menu-bar`. They take the entry shape of
`:controller-commands`, with no `:keys`. A file declares at most 32. A name may appear under both kinds, each with its
own title. A name repeated within one kind is refused.

```janet
(declare-permissions {:id "dev.example.watcher" :name "Build Watcher"}
  {:kind :menu-bar
   :commands [{:name :rerun :title "Rerun"}
              {:name :mode :title "Watch Mode"}
              {:name :open-build :title "Recent Builds"}]})

(uniterm/set-menu-bar-menu
  [{:title "Build Watcher" :value "Failing"}
   {:status "Last run: 2 minutes ago"}
   :separator
   {:action :rerun}
   :separator
   {:heading "Watch Mode"}
   {:choices :mode :selected "save"
    :entries [{:title "On Save" :symbol "square.and.arrow.down" :value "save"}
              {:title "On Commit" :symbol "arrow.triangle.branch" :value "commit"}]}
   :separator
   {:heading "Recent Builds"}
   {:list :open-build :entries [{:title "#41 passed" :value "41"} {:title "#40 failed" :value "40"}]}])

(def reader (uniterm/command-events))
(uniterm/each-command reader {:rerun rerun :mode set-mode :open-build open-build})
```

| Element                                           | Draws                                                          |
| ------------------------------------------------- | -------------------------------------------------------------- |
| `{:title text :value text}`                       | The script's title with a value on the right. At most one, shown first |
| `{:status text}`                                  | A grey line that cannot be chosen                              |
| `{:heading text}`                                 | A section heading                                              |
| `:separator`                                      | A separator                                                    |
| `{:action :name}`                                 | A row titled as the file declared the command                  |
| `{:choices :name :selected value :entries [...]}` | A pick-one group. The selected entry has a checkmark           |
| `{:list :name :entries [...]}`                    | A list                                                         |

- An entry is `{:title text :value string}` and may carry a `:symbol`, an SF Symbol name. It never has a subtitle.
- `set-menu-bar-menu` replaces the script's whole part of the drop-down, while it is closed and while it is open. It
  spends no turns. A layout that breaks a rule is refused whole, and the drop-down stays as it was. The newest layout
  shows at most once for each run-loop turn.
- An element's kind comes from its key. A struct with two kind keys, and any bare keyword but `:separator`, are refused.
  So is an action, group, or list that names a command the file did not declare under `:menu-bar`.
- A layout holds at most 64 rows. Each element counts for one, except a group or list, which counts one for each entry.
  Text is at most 256 bytes. It is refused past that, and shown neutralized and cut to 120 characters. A `:value` and a
  `:selected` are strings of at most 256 bytes, never cut. The layout as JSON is at most 32 KiB, and an SF Symbol name at most 128 bytes.
- Before the first call, the drop-down holds only uniterm's lines. The layout belongs to the run. `remove-menu-bar-icon`
  keeps it, and the next icon shows it. It goes when the run's authority ends.
- Choosing a row records a command event, read through `command-events` and `each-command`. Its `:input` is
  `:menu-bar`. It has no `:pane` and no `:window`. An entry's event also has a `:value`, the string the script set. An
  action's event has none.
- Choosing a row brings nothing forward, and the drop-down works while another app is in front. Choosing an entry moves
  no checkmark. The checkmark moves when the next layout selects the entry.
- A stopped script keeps its icon, dimmed. Its drop-down shows uniterm's header, a line that says it is stopped, and
  Revoke. The script's part steps aside until it continues. The line names `fg` only for a script that has a terminal.
- A file that declares only `:menu-bar` can read events and use `each-command`. Its commands never reach the command
  palette or the keys.

## Zoom and Windows

A program that holds `:pane-zoom` can zoom a pane it controls. A program that holds `:window-open` can open one window.
A program that holds `:window-placement` can place its own window.

- `zoom-pane` zooms a remote-controlled member of the program's group, in the program's window or the one it opened. It
  never zooms the program's own pane. It answers `{:outcome ...}`, where the outcome is `zoomed`, `already-zoomed`, or
  `not-a-member`. The first two carry a `:zoom` record. A window holds one zoom, so a second call answers
  `already-zoomed`. The user ends any zoom with Zoom Pane, a split, a close, or a move of focus to another pane.
- `unzoom-pane` ends a zoom. The outcome is `unzoomed`, `not-zoomed`, or `not-a-member`.
- `open-window` opens one window on the primary display, holding the new panes its layout names. It answers
  `{:outcome ... :window-id ... :panes [...]}`. A program opens one window, and a second call is refused after the user
  closes the first.
- `place-window` moves the program's own window to the audience display. It answers `{:outcome ...}`.
- Both window calls need exactly two separate displays. The outcome is `full-screen` when each display has its own
  Space, and `shared-spaces` when they share one. With `mirrored-displays`, `one-display`, or `no-audience-display`, the
  call changes nothing, and `open-window` opens nothing.
- A pane the user pops out into a window of its own leaves its group, and the identities that named it name nothing.
  Every controller acting from it is revoked. A call that names such an identity fails as not found.

## Layouts

A layout names a pane that is already open by `{:pane-id "..."}`. The keys `:pane` and `:window` are retired in a layout
and refused by name. A reply to `request-layout` is `{:window-id ... :panes [...]}`, with a struct of `:window-id`,
`:pane-id`, and `:tab-id` for each leaf, in order.

## Opening a File

`open-file` opens one file the way your own open from Finder routes it. The router picks the applet that opens the
file, and a choice you saved for its type holds. The call never walks to a pane, never asks which applet opens it, and
never hands the file to another app.

```janet
(uniterm/open-file "/Users/me/notes/plan.md" :pane viewer)
(uniterm/open-file "/Users/me/project")
```

- The path is absolute. It must lie inside a directory that the script's `path-read` power holds, and uniterm opens it
  there before anything else looks at it. A path outside that scope gets one answer, whatever it names. The file is
  routed and opened by its real path, the one that check judged.
- uniterm looks at the path one name at a time, through a helper process for its drive. A path that takes more than half
  a second shows in the window's banner, where Cancel ends the call as `:refused`, with "The open was cancelled."
- A path that could not be checked, such as one on a drive that stopped answering, fails as `:failed`. The message
  starts with "That path could not be checked." A path outside the scope can get this answer too: when a folder of the
  scope is on a drive that does not answer, and when the script already has 4 paths being looked up. For a path outside
  the scope, the answer does not depend on what is at the path.
- A file that a viewer reads before it opens, such as a tab file, may have a question to ask. When you pressed a key or
  moved since the script asked, the question waits in the banner behind an Open button, and the call waits with it.
  Dismissing it ends the call as `:refused`, with "The open was cancelled."
- A script that exits, or loses its control, withdraws the opens and commands it is still waiting on.
- With `:pane`, a pane identity the script may control, the file opens as a tab in that pane. The pane must be the
  applet that opens the file, and that applet must take a file as a tab. Two opens naming one pane land in it as two
  tabs.
- With no `:pane`, the file opens in a new pane only when its applet never takes a file in place, such as the terminal
  for a folder. The new pane goes beside the script's own pane. For a program that runs in no uniterm tab, it goes where
  `open-pane` with `:own-window` puts it. It joins the script's group, as a pane from `open-pane` does, and starts disconnected. It needs
  `pane-control`. A pane that loads a page, such as the browser's, also needs `browser-navigation`, whatever the file
  holds. With no room beside the script's pane, the call fails and no window opens.
- A file whose applet takes files as tabs, with no `:pane` named, and a named pane that does not open the file, fail as
  `:not-found`. So does a file that several applets open equally, and one no applet opens. Nothing is asked.

The reply is `{:outcome "opened" :window-id ... :pane-id ... :tab-id ...}`, with `:new-pane true` when the call made a
pane. A failure raises a struct of `:kind` and `:message`. A missing `path-read` or `browser-navigation` power is
`:refused`, and its message names the power. A missing `pane-control` is `:not-found` instead, since no pane the
script may address opens the file then. Its message names the power too. A tab or a pane the call adds spends one `opening` turn, and a call past its budget is `:rate-limited`.

A tab file, `.uniterm-tabs` or `.uris`, opens in a new browser pane, as your own open of it does, with the same tabs and
only the selected tab loading. It needs `pane-control` and `browser-navigation`, whatever the file holds, and the
call checks both before it reads the file.

- A file that lists more than 15 tabs asks the same sheet your own open asks, before any pane exists. While it is up, a
  second script open into that window is refused. When you cancel, the reply is `{:outcome "cancelled"}`, which is an
  answer, not a failure.
- The open spends one `opening` turn. With a sheet, the turn is spent as the sheet shows, and a cancel keeps it spent,
  so a script cannot ask again and again. Past the budget the call is `:rate-limited` and no sheet shows. A confirmed
  sheet spends nothing more. With no sheet, the turn is spent when the pane is made. The sheet spends no `questions`
  turn.
- After the read, and again after the sheet, the call checks every power, the script's own pane, and room once more. A
  power that ended or a pane that closed meanwhile makes no pane, and the call fails. A turn a sheet took stays spent.
- A file the browser cannot read, such as one whose tag names another type, is `:refused` with the reader's message.
- The new pane joins the script's group and starts disconnected, as a pane from `open-pane` does. Its tabs came from the
  file, so they are not the script's tabs.

A web address opens through the browser's own `open` command, under `browser-navigation`, in a browser pane the script
made.

## Remembered Folders and Links

A remembered approval names a folder by the path as it was written. That holds for a `path-read` directory, a
`host-launch` directory, the folder of an input file, and the read folders and start folder of a driver package. Any
part of that path can be a link, such as `/tmp` on macOS or a projects folder that lives on another drive. The approval
records which parts were links when the sheet showed the folder, and each part is held by itself.

The rules, by example:

| You approved | Later | uniterm |
|---|---|---|
| `~/slides`, a link to `~/work/slides` | `~/slides` leads to `~/talks` | Does not ask, and follows the link |
| `~/slides`, a real folder | `~/slides` is a link | Asks once, then follows the link |
| `~/slides`, before uniterm recorded links | Nothing changed | Asks once, and records which parts are links |
| `~/work`, by running a program on `~/deck.md`, a link to the file `~/work/deck.md` | `~/deck.md` leads to the file `~/private/deck.md` | Asks, since you approved `~/work` and not `~/private` |

The same rules hold for controllers, package drivers, and input files. The reasons behind them:

- Approving a link approves the link itself, so it goes on working when you point it elsewhere. uniterm does not assume
  that a folder you allow is a real one.
- A real folder that turns into a link may have been swapped by a program or a repository. You approved the folder that
  was there, so uniterm asks before it follows the link.
- When the file you run a program on is itself a link, the approval is for the folder of the file it leads to. The sheet
  names that folder, so another folder needs its own approval. A link to the folder is still followed.

In detail:

- **A part that was a link** is followed wherever it leads later, with no new question, however often it moves. This
  holds also when it comes to lead into a protected place.
- **A part that was a real folder, and is a link now,** makes uniterm ask once more. Trusting it again records that
  part as a link too.
- **A part that was not there** counts as a real folder in a first approval. A trust choice given while a part cannot
  be reached, such as while its drive is not mounted, keeps what an earlier approval of the folder, or of one above it,
  recorded of that part and of those below it. The run it starts is held to the same.
- **An approval from before uniterm recorded links** asks once more, then records what it showed. The rest of the
  approval stays as it was.

Links inside the place a link leads to are part of where it leads, so they are followed. The parts of the written path
after a link are still parts of that path. One that becomes a link asks, also when it does so because the link above it
now leads somewhere else.

The review sheet says why it asks, once for the approval rather than once for each folder. A first review also names
each asked folder that is a link. The sheet says which part is the link and where it leads, and that a trust choice
keeps following that link. Controllers & Permissions shows the same of a folder as it is now.

A link that leads nowhere, such as one onto a drive that is not there, is still a link. It is recorded as one. A folder
that is missing below a link is only a missing folder.

A folder below an approved folder is covered by it, so the same rules apply to the path down to it. A link below the
approved folder asks. So does a folder below an approved link that now lies in a protected place under the link's
target, which the approval left out.

A drive that does not answer behind an approved link asks nothing new. The link can be seen, so when it and every part
before it are approved, a run starts. It is held to what the approval records, so each open looks again, fails while the
drive is silent, and refuses a link that the approval does not record. A launch is judged when it happens, so it asks
while its folder cannot be checked.

Any other folder that could not be checked is taken neither for a real folder nor for a link, such as one whose link
cannot itself be seen. An approval does not cover it, and the next run looks again. When it is a folder the run asks
for, the sheet offers no trust choice. Allow for This Run still works there, and the run then follows that folder
wherever it leads for as long as it lives. A run's input folder is followed the same way after Allow Once too, with the
protected places inside where it leads still left out. The sheet names the folder as written. A command may name a base
folder by its real path there, and an image loads only from inside where the written folder leads.

A live run holds its folders the same way. It stops reading a folder once a part of the path that was real is a link,
including a run allowed with Allow for This Run. That holds for a script's path reads, a driver's read grant, and the
images a text viewer shows from the folder of an input file.

An input file's folder is the folder as the command was given it. A relative path starts at the command's working
directory by its real path. When the input file itself is a link, and not only its folder, the folder is that of the
file the link leads to, by its real path. So when the file's link later leads to a file in a folder you did not approve,
uniterm asks again.

An input file can also be given by its real path, and a driver can name real paths. An approved folder covers such a
path while it lies where the approved folder leads and outside the protected places.

## Adopting a Restored Group

After a relaunch, the layout a program's earlier run left comes back as panes with no owner. A script file that runs
again can ask to take that group back, so its next layout places the restored panes and opens no second set.

- `adopt-group` asks to adopt the restored group on the program's own pane. It takes nothing. It needs the declared
  `:pane-control` permission, and it spends no turns.
- It answers `{:outcome ...}`. The outcome is `none-waiting` when no restored group on that pane names this controller.
  It is `cannot-adopt` when one does and cannot be adopted as it stands. It is `denied-earlier` when the user denied that
  group before and has not chosen Ask Again.
- Otherwise the call waits for the user, who answers in Pending Requests, and the outcome is `allowed`, `denied`, or
  `withdrawn`. A run that ends, a group that dissolves, and a member the user disconnects all withdraw the request. An
  `allowed` answer also holds `:members`, a struct of `:window-id`, `:pane-id`, `:applet`, `:title`, and `:mode` for each
  pane the program now owns. The user's Allow sets each member to its saved mode. It starts no program.
- A group is offered only to a verified run of the controller its record names. A signed file and a package match across
  versions. An unsigned file matches only the same bytes. A program that talks to the socket directly, and a script
  with no declaration, are refused. Give Group on a pane's control badge hands a group over by hand.
- A call from a program with no pane of its own, from a pane that is disconnected, or from a program that already owns
  a group at its pane is refused. A second call while one waits, and a layout while one waits, are refused as busy.
- Place the adopted panes with a later `request-layout` that names every one by `:pane-id`. It may open new panes too.
- **Tabs.** A terminal or browser tab carries a mark when the owner of the pane's group opened it: the first tab of a
  pane the program made, a terminal tab it opened with `open-tab`, and a browser tab it opened with `open`. A tab the
  user opened carries none, nor does a tab a driver or another program opened, a pop-up a page opened, or a tab brought
  back with Reopen Closed Tab. The mark is saved with the tab and records who opened it. It grants nothing. A file saved
  before the mark existed has no marks.
- Allow, and Give Group on the pane's control badge, hand the marked tabs to the program that gets the group. The tabs
  follow the group, so they go to whoever the user gives it to. A viewer hands over every tab it holds, as under
  [Viewer Tabs](#viewer-tabs). The request row names the tabs it gives under each pane, and the Give Group item names
  them in its subtitle. A terminal, browser, or File Explorer with no marked tab says the program gets no tab there and
  can open its own, with `open-tab` in a terminal or a File Explorer and with `open` in a browser.
- Past 10 tabs, or 800 characters of subtitle, the Give Group item counts the tabs. Choosing it then shows a sheet that
  names every tab, and gives nothing until the user chooses Give Group there. Cancel takes Return and Escape.
- While a terminal, browser, or File Explorer pane is remote-controlled, a marked tab belongs to the group's owner. Every
  change of the pane's control, such as the user's Disconnect and Enable or a driver's attach and detach, ends the
  owners and the run state of the tabs, and the app then gives the marked tabs back. While the pane is disconnected its
  marked tabs have no owner, so the program cannot command them. A tab the user opened never becomes the program's.
  Revoke, and the end of the run, leave every marked tab with no owner until the user gives the group again.
- A File Explorer tab follows the same rules as a marked terminal tab: the pane's first tab when the program made the
  pane, and each tab the owner of the group opened with `open-tab` or `open-file`. Its mark is not saved, so none
  survives a relaunch. A File Explorer tab the user opened carries none.
- A browser tab's events keep their numbers across a change of control. The change takes a number of its own, one past
  the newest event, and no event sits at it. A `next-events` cursor below that number is refused as `ended`, with text
  that names the change of control and its number, also when the cursor was caught up. A cursor equal to the number
  reads every event kept after the change. A call with no cursor adds `"changed"` to its reply, the number of the tab's
  latest change, when it has one. A waiter fails with the same text. So does a command that names an injection, a
  result, a save, an interception rule, a breakpoint, or a raw-events session the change ended. It keeps the kind it had
  and says which change ended the handle. The app remembers the last 256 ended handles, and an older one reads as
  unknown. Nothing that happened while the pane was disconnected is counted or kept.

## Exec Drivers

An exec driver finds its own pane in the app's hello, as `pane-id`. It names that pane in every `command` and in a
first `layout`.

- A `command` frame names its pane with `pane-id`, and the applet type and schema version it was written for with
  `applet` and `schema`. A command for an applet with tabs also names `tab-id`. A frame with no `pane-id`, or with the
  old numeric `pane`, is refused by name.
- A command that names the driver's own pane must carry the `applet` and `schema` its hello named. Any other value is
  refused by name. It keeps working after the user disconnects the pane or revokes the run.
- A `find` frame takes the same query as `find-tabs` and `find-panes`, as `subject`, `applet`, `owner` (`me`, `other`, or
  `user`), `title`, and `order` (`first`, `last`, or `nearest`). It answers `{"results": [...]}`.
  A driver finds its own pane and every tab of it, including after the user
  disconnects the pane.
- A layout body names an open pane by `{"pane-id": "..."}`. The driver's own pane is the one its hello named, and a layout
  that does not place it is refused by name.
- Attaching a driver to a pane and detaching it change the pane's control, as the user's Disconnect and Enable do, and
  each takes a change-of-control number in a browser's events. A controller that owns the pane's group keeps the
  terminal and browser tabs it opened there across both, and the driver keeps its own pane. See
  [Adopting a Restored Group](#adopting-a-restored-group).

### Driver packages

A pane may name a driver package instead of a bare executable. A package is a folder with a `controller.json`, the same
file a controller package has, and the same signature file beside it. The descriptor says `"role": "driver"`. A
package with no role is a controller. A pane refuses a controller package by name, and `uniterm run` refuses a driver
package by name.

- A driver package's entry is `{"kind": "native", "path": "..."}` or an interpreter entry, which "Script driver
  packages" below describes. A Janet entry is a controller's, so a driver package never has one.
- A layout names the package as `"exec": {"package": "/abs/folder", "argv": [...]}`. The `argv` holds the arguments
  after the entry, and may be left out. A relative package path is refused. The declaration is inert. Nothing is read
  or run until the user chooses Run.
- On Run, uniterm reads the folder once, off the main thread, and copies it into a private run folder. It checks every
  file against the descriptor's digests, checks the descriptor's signature when one is present, checks that the native
  entry loads only the system's libraries and the package's own files, and checks the entry's code signature. A failure
  names the absolute path uniterm looked at. Nothing asks and nothing runs. A package that has moved fails the same
  way.
- What runs is the copy's entry. Changing the package's own files after the launch changes nothing about the run. The
  copy lasts until the driver's process and its output both end, and uniterm removes it then.
- The launch asks once, in one prompt. It names the package's name, ID, version, signing key or the lack of one, the
  folder it was read from, the arguments after the entry, the directory, and each environment value. It lists the powers
  the package declares. It says what was verified, and that the system libraries the entry loads are not. The prompt
  offers Allow Once and Deny. There is no Allow in This Pane, and a controller's host-launch grant never covers a
  package. Each Run verifies and asks again.
- The pane's strip and the panel name the driver by the package's own name and ID, never by the copy's folder.

The descriptor of a driver package takes these fields beyond a controller's.

- `"role": "driver"` sets the role. `"controller"` is the default.
- `"environment"` lists the names of the variables the package reads, at most 64. A declaration may supply only names
  the package lists. A name that starts with `DYLD_` is refused. The values are asked for at Run, as for a bare
  executable, and a layout never holds one.
- `"skip"` lists folder names to leave out at any depth, at most 64. The signer, the reader, and the copy all skip
  them, with everything inside. A skipped folder counts nothing toward the entry bound. Only a real folder is
  skipped. A link or a file with a skipped name is refused as anywhere else. A listed file may not lie inside one. A
  name is one folder name, so it is never empty, never holds `/`, and is never `.` or `..`. Names compare as the disk
  compares them: `__PyCache__` is `__pycache__` on a volume that ignores case, and a decomposed spelling is the
  composed one. The descriptor therefore may not list two names that differ only that way, and the reader, the signer,
  and the copy skip the same folders on every volume.
- `"read-start-folder": true` declares the folder the driver starts in as its read scope. uniterm resolves that folder
  once and uses the resolved path as the working directory. The prompt shows the folder as the declaration names it,
  and where that leads. A trust choice saves it as named, per "Remembered Folders and Links". A folder that is missing
  or is not a folder fails before the prompt.
- uniterm looks a driver's launch folder up before it asks about the launch. A driver that needs environment values
  asks for those first. The prompt names where the folder leads, and the driver starts there, so a relative path the
  driver sends starts there too. A pane's grant covers that folder, and not another one that a link leads to later. A
  controller's approval follows the links it recorded, per "Remembered Folders and Links". A folder that could not be
  checked ends the launch with the reason, and Run tries again. That holds for every driver, with or without a package.
- Just before the start, uniterm checks the folder and the approval again. A launch whose folder now leads elsewhere,
  whose approval ended, or whose pane lost the controller that held it does not start. Run judges it afresh.
- `"permissions"` takes only the powers a driver holds: `clipboard-read`, `clipboard-write`, `path-read` with its
  directories, `pane-capture`, `driver-commands`, and the browser kinds. A driver acts for its own pane, so
  `pane-control`, `host-launch`, and the window kinds are refused. `driver-commands` takes no scope. The commands are
  reviewed when the driver declares them.

A declared power is a limit and not a grant. The driver still asks at the time of use, and the user still answers. A
verified driver that asks for a clipboard, browser, capture, command, or read power its package did not declare is
refused with an `error` frame that names the missing declaration. No prompt shows. A path request must lie inside the
declared directories and the start folder. The launch prompt grants none of these powers, and Allow Once covers the
launch only.

### Script driver packages

A driver written in Python, Node, Ruby, Perl, or Janet ships as a package whose entry is an interpreter entry. The
descriptor fixes the command line. The user chooses the interpreter.

```json
"entry": {"kind": "interpreter", "path": "main.py", "command": "python3",
          "suggested-path": "/opt/homebrew/bin/python3", "flags": ["-B"]}
```

- `command` is one bare name such as `python3`, of at most 64 letters, digits, `.`, `_`, `+`, and `-`, starting with a
  letter or a digit. It holds no `/`. `suggested-path` is an absolute path the launch prompt fills in. `flags` lists
  at most 32 flags that sit between the interpreter and the script. `path` is the script, which the descriptor lists
  like any file. Only a driver package may have an interpreter entry.
- uniterm runs the interpreter with the descriptor's flags, then the copy's script, then the declaration's arguments.
  The declaration adds nothing before the script. uniterm does no search of `PATH`.
- The first launch of the package asks for the interpreter's absolute path, in a field under the prompt that is filled
  in with the suggestion. Allow Once and the trust choices stay off until the text is an absolute path. Every later
  launch shows the path that was bound, and the prompt takes no other.
- uniterm keeps the choice in `interpreters.json`, beside the policy file and apart from approvals. A binding is picked
  by the package's ID, its interpreter command, and its signing key. Two packages that share an ID but differ in
  command or key each ask for their own, and a new version that changes its command asks again. A binding survives a
  new version and a revoked approval, and it grants no power. Controllers & Permissions lists each binding with its
  command and key. Change Interpreter edits one binding, and Remove Binding asks again at the next launch. Neither
  touches another package's binding.
- A binding file this uniterm cannot read is left as it is and never written over. An interpreter the user picks then
  applies to that launch only, and the prompt says it is not kept. A declaration, a layout, and a program's layout
  request never carry an interpreter path. A request that names one is refused, and a layout file that holds one reads
  as damaged.
- The interpreter is spawned by the path as typed. A virtual environment's `bin/python3` and a shim script work as they
  are. Whatever the interpreter re-launches, such as a Homebrew Python that starts `Python.app`, inherits the run, and a
  remembered approval holds across it.
- An environment variable reaches the interpreter only when the descriptor's `environment` lists it. A declaration
  that names a key the descriptor does not list, such as `LUA_INIT` or `PYTHONSTARTUP`, is refused for any
  interpreter. A key the descriptor does list comes from the verified descriptor, so it is the author's choice, and it
  receives the value the user types. That holds for a hook key too.
- A Python library vendored as `vendored/__init__.py` and `vendored/_internal.py` is a listed file. Leading underscores
  are allowed in a packaged path. List `__pycache__` under `skip` so the folder Python writes beside a module does not
  refuse the package. The script's own folder is first on Python's search path, so a vendored module imports from the
  copy.
- The prompt says what uniterm verified: the package's files, and the command line the descriptor fixes. It says what
  it did not: the interpreter and its install, its startup files, the modules the script imports from outside the
  package, and settings such as `HOME` that change where the interpreter looks. uniterm never reads the script or the
  interpreter to find what either loads. A script that imports an unpackaged module runs with no warning and no
  bundling.
- Before the spawn uniterm reads the copy once more and checks every listed file against its digest. A copy that
  changed while the prompt waited does not run. The bound path must lead to a file the user can execute, or the pane
  says where to change it.

### Driver commands

A driver declares commands the way a Janet controller does. The user runs one from the command palette, or from a key.
Every frame here is one JSON line, the exec protocol version is still 0, and the app's hello is the same one it always
sent. A driver that never declares a command gets no command frame.

- The driver sends `{"type":"declare-commands","id":1,"commands":[{"name":"rerun","title":"Rerun","keys":["cmd-shift-r"]}]}`
  after the hello. The `id` is required, as in every request.
- A command has a `name` and a `title`, and may have `keys`. A key is the spelling under "Commands" above, written as a
  JSON string without the colon, such as `"cmd-shift-g"`. A different spelling of the same key is the same key. The
  bounds are a script's: at most 32 commands, 10 keys on one command, and 64 keys in all. A name is at most 64 bytes of
  lowercase letters, digits, hyphens, and underscores. A title is at most 80 bytes with no control character. A name
  or a key used twice is refused. So is a key the app does not know, and a field of a command other than `name`,
  `title`, and `keys`.
- The reply waits for the user. The panel offers Allow for This Run and Deny, with no Allow Once, and lists every
  command with its keys. On Allow, the reply is `{"type":"reply","id":1,"result":{}}`. Nothing is live before that
  reply, and the app writes it before any invocation.
- A refusal is an `error` frame, with a `code` and a `message`. `refused` says the user denied it, the request ended
  before the user answered, the user revoked the driver, or the run already declared. `bad-argument` says the list
  breaks a rule above, and the message names the part. `busy` says the driver has too many requests waiting in the
  panel. A refusal for `bad-argument` or `busy` uses up nothing, so the driver may send a fixed declaration again.
  Any other declaration reaches the panel once in a run. A denial holds until the run ends, and the panel offers no Ask
  Again.
- The grant lasts for the run. The launch approval and a controller's host-launch grant never give it, and nothing is
  remembered, so the next run asks again.
- While the grant holds, the palette lists each command from the driver's own pane, and from any remote-controlled pane
  of a group the driver owns. The row shows the title the driver wrote and the word Controller. It names the driver as
  the panes' chrome does, such as `perl (driver 1, PID 4242)`. A key goes to the driver in a pane whose body opts in, as
  under "Keys" above. At the driver's own pane the driver's keys take the place of a group owner's. Disconnecting the
  driver's own pane does not end the commands. Disconnecting any other pane of a group ends them in that pane. Revoke
  All Controllers ends them everywhere, and the pane offers it whenever its driver holds the grant, even when the driver
  owns no group.
- The app pushes `{"type":"invocation","command":"rerun","pane":"p:...","input":{"kind":"palette"}}` when the user
  runs a command. The `pane` is the identity of the pane whose content had the keyboard, the same text a pane has as
  `pane-id`. The `input` is `{"kind":"palette"}`, or `{"kind":"key","key":"cmd-shift-r"}`, with the key in its canonical
  spelling. The app checks the driver's grant when it queues each invocation. A revocation drops the ones still
  queued, as below.
- On a revocation the app pushes `{"type":"commands","state":"ended","reason":"revoked"}` to a driver that held the
  grant. Its rows and keys leave first. The driver keeps its own channel, its commands, and its events. A declaration
  still waiting leaves the panel, and its error says the request ended. Invocations the app has queued and not yet
  written are dropped. The replies and events queued beside them stay, in order, and a frame being written is
  finished. When the run ends, the app closes the channel and writes nothing more.

### Driver read access

A driver asks for a read scope while it runs. The user allows it for that run. The driver can then name paths inside the
scope in its commands, and uniterm opens them as it does for a controller that holds `path-read`. The exec protocol
version is still 0, and the app's hello is the same one it always sent. A driver that never asks reads no path.

- The driver sends `{"type":"request-read","id":2,"directories":["/Users/me/Pictures","./trip"]}` after the hello. The
  `id` is required. A list holds 1 to 32 directories, each a string of at most 1024 bytes. A key other than `id` and
  `directories` is refused by name, as in every frame.
- A relative directory, in the request or in a later command, means a place under the folder the driver started in. That
  is the directory its declaration names, or the user's home when it names none. A driver started in `~/Pictures` that
  names `./trip` means `~/Pictures/trip`. The app resolves it before it checks the scope, and a reply reports the
  resolved path. A `..` is refused, as it is in an absolute path.
- The reply waits for the user. The panel offers Allow for This Run and Deny, with no Allow Once. It lists the
  directories and any protected place they lie in, name, or leave out. On Allow, the reply is
  `{"type":"reply","id":2,"result":{"directories":["/Users/me/Pictures","/Users/me/Pictures/trip"]}}`, with the resolved
  directories. Nothing reads before that reply, and the app writes it before any path command can read.
- The grant governs what uniterm opens and reports for the driver. It does not limit what the driver process itself can
  read, and the panel says so.
- A refusal is an `error` frame, with a `code` and a `message`. `refused` says the user denied it, the request ended
  before the user answered, the user revoked the driver, the run already asked, or the package did not declare the
  directories. `bad-argument` says the list breaks a rule above. `busy` says the driver has too many requests waiting in
  the panel. A refusal for `bad-argument`, `busy`, or an undeclared directory uses up nothing, so the driver may send a
  fixed or narrower request again. A second request while the first waits is refused at once. Any other request reaches
  the panel once in a run, and a driver that needs another directory needs a new run. A denial holds until the run ends,
  and the panel offers no Ask Again.
- The grant lasts for the run. The launch approval and a controller's host-launch grant never give it, a saved layout
  holds no scope, and nothing is remembered, so the next run asks again.
- The grant holds each folder to the links the panel showed. A link that was there is followed wherever it leads
  later. A part that was a real folder and becomes a link stops being read.
- A request that names a folder which could not be checked, or that needs a declared folder which could not be, fails
  with `failed`. Nothing is granted or remembered, and the driver may send it again.
- A command that names a path before the grant stands is refused as having no grant. A path outside the scope is refused
  with one error, whether it is missing, unsupported, or denied. A driver has at most 4 path walks running at once, and
  the rest fail as paths that could not be checked.
- A revocation pushes `{"type":"read","state":"ended","reason":"revoked"}` to a driver that held the grant. Reads still
  queued fail. A path command sent afterwards is refused as having its grant ended. The driver keeps its own channel. A
  request still waiting leaves the panel, and a request after a revoke is refused. The pane's control badge names the
  scope's directories while the grant stands, and offers Revoke.
- Every reply and event sent to the driver is built with the access the grant gives it, so each applet redacts for a
  driver as it does for a controller that holds the same scope. A driver with no grant, a pending request, a denial,
  or an ended grant gets the empty access, which is what it got before the request existed. A `shown` event from the
  image viewer carries the image's path, index, and count while the scope holds the image, and only `outside-scope`
  otherwise. The access is the one the driver holds when the reply or event is built.
- A reply still pending when the grant ends fails with a `refused` error that says the grant ended. A `wait` on the
  driver's own image pane that started under the grant is such a reply. The failure reports no effect undone, since a
  wait changes nothing. The driver keeps its channel, and a later event or reply carries the empty access. A command
  sent before the grant and delivered after it is built with the access at delivery.
- A reply that carries nothing from the grant is the exception. The browser's `wait-save` is one. It stands when the
  grant ends, and the pane answers it.

### Driver captures

A driver captures a pane or one of its tabs as a PNG, and reads the image back in chunks. The user allows the power for
the run. The exec protocol version is still 0, and the app's hello is the same one it always sent. A driver that sends
no capture frame runs as before. A uniterm built before these frames refuses a `capture` by name, and takes no other
action.

- `{"type":"capture","id":3,"pane":"p:...","of":"content","tab":"t:..."}` captures. `pane` is the identity the hello
  and a find return, and it is required. The driver's own pane is the one its hello named, and the other targets are
  remote-controlled members of groups the run owns. `of` is `content`, `pane`, or `full-page`. A `content` or
  `full-page` capture names a tab in `tab`, the string a find returns. A `pane` capture names the pane and no tab.
  A frame with no `pane` is refused by name and ends the driver, as a `command` with no `pane-id` is. A `pane` capture
  that names a tab, and a `content` or `full-page` capture that names none, are answered with `bad-argument`. A
  capture never selects a tab.
- The reply is held until the PNG is ready, and matches the request by `id`, like any reply. It is
  `{"handle":"h1","size":1234,"clamped":false,"scale":2}`. `handle` is a string. `size` is the PNG's bytes. `scale` is
  the image's pixels per point after any clamp, which is the density the PNG records. `clamped` says the image holds
  less than the target, so `clamped` with `scale` tells a cropped image from a scaled one. The time bound starts when
  the capture starts, not when the user is asked. A driver cannot cancel its own pending capture. The user's cancel
  and the time bound end it. A second capture of a pane that has one pending is refused with `busy`.
- `{"type":"read-result","id":4,"handle":"h1","offset":0}` reads a chunk. `offset` counts raw bytes. The reply is
  `{"data":"...","offset":0}`. `data` is the chunk's bytes as base64, and `offset` echoes the read, since replies
  arrive in any order. A chunk holds at most 512 KiB of raw bytes, which fits a 1 MiB frame after base64. It may hold
  fewer. A driver advances by the length of the bytes it decoded, and has read the image when the offset plus that
  length reaches `size`. A read does not free the handle, so a chunk may be read again.
- `{"type":"discard","id":5,"handle":"h1"}` frees a handle, and answers `{}`. A driver discards a handle it no longer
  needs. The run's end, a revoke, and the target pane's close free the rest.
- A handle belongs to the run's attachment. A read or a discard of another driver's handle, of one that is unknown,
  and of one already freed, answers the same `not-found`. A handle freed by the target pane's close answers that way
  too. A tab holds 16 handles, and a run keeps at most 32 MiB of results together with the browser's.
- The panel row for a capture offers Allow Once and Allow for This Run, names the pane and what the capture shows, and
  says a capture reads whatever the pane shows. The power covers the driver's own pane and the remote-controlled members
  of its groups alike. Allow Once covers one capture, and its handle reads after the capture finishes. A capture of a
  pane that shows a file the driver's read scope does not hold is refused with `outside-read-scope`. A verified
  package that did not declare `pane-capture` is refused with `refused`, and the user is never asked.
- A revoke ends the power and fails every pending capture, including one of the driver's own pane. It also ends every
  handle. The driver keeps its own applet commands and events. A capture of the driver's own pane after a revoke is
  refused. The run's end and the pane's close end the same things. A capture of the driver's own pane does not fail when
  the user changes the pane's mode. A capture of a member does fail when the member loses remote control, leaves the
  run's groups, or changes owner.

The error object of any reply may carry a `reason` beside `code` and `message`. A reason appears only for the reasons
in the table below. A refusal for a bad argument, a missing place or pane, `busy`, an undeclared power, or a failed
`read-result` carries a `code` and a `message` alone. Each reason rides one fixed `code`:

| Reason | Code |
| --- | --- |
| `unselected-tab` | `refused` |
| `pane-hidden` | `refused` |
| `window-minimized` | `refused` |
| `no-content` | `failed` |
| `too-large` | `failed` |
| `render-failed` | `failed` |
| `unsupported-content` | `refused` |
| `timed-out` | `failed` |
| `cancelled` | `failed` |
| `page-blocked` | `failed` |
| `tiles-unavailable` | `failed` |
| `outside-tab-scope` | `refused` |
| `unknown-tab` | `not-found` |
| `outside-read-scope` | `refused` |
| `ended` | `refused` |
| `denied` | `refused` |

- A driver acts on the `code`. A newer uniterm may send a reason this table does not have, since the capture reasons
  only grow. A driver that does not know one treats it as its code does. A `no-content` on a tab that is still loading
  is retryable, so a driver may send the capture again after a short wait. Every error on a `capture` frame means nothing
  was captured.
- `ended` says the run's authority ended while the capture or a read waited: the user revoked the driver, the run or
  the pane ended, or the target left the run's groups. `denied` says the user answered Deny, or denied the power
  earlier in the run. The driver's next capture is refused the same way until the user chooses Ask Again in Window >
  Pending Requests. A refusal for a verified package's undeclared power, a full-page capture of a pane that is not a
  browser (`unsupported-content`), and a tab the pane does not have (`unknown-tab`) never reach the user.
- A read of a held result runs when the app's outbound queue has room, so a driver that sends every read of an image
  before it reads its stdin gets every chunk and is not ended. The same hold covers a browser's `read-result` commands,
  and the two share one count. The app promises a floor on the reads it holds, never an exact count, and never
  publishes the room it waits for. A read past the count is refused with `busy`. A `busy` on a `read-result` leaves the
  handle readable, so the same read is safe to send again once the driver has read its replies.
- A revoke drops the chunk replies the app queued and has not yet written, and writes an `error` for each one's `id` in
  its place, with the reason `ended`. A reply the writer already took is written whole, once. A `read-result` error after
  a revoke therefore means the chunks the driver already has are partial. Other queued replies and events keep their
  place.

## Budgets

A program's commands that take the user's keyboard or change what is in front of the user spend a budget. The budget
bounds the user's screen, input, and attention. It sets no limit on CPU, memory, network, or disk.

Each source of program commands has its own budget. A program run from a terminal session spends the session's budget,
so every run in that session shares it, and starting a run again never refills it. A controller run outside a terminal
spends its controller's budget, keyed by its controller ID, or by its file's hash when it has none. Any other program
spends the budget of its connection. An exec driver spends the budget of its run, on its own pane and on every other pane
it commands, and a new Run or Restart starts a new one. Its error code for a refused command is `rate-limited`.

There are four kinds of budget, named by what a command takes from the user. Spending one kind never refuses another.

| Kind        | A command that                            |
| ----------- | ----------------------------------------- |
| `keyboard`  | moves the keyboard within a pane          |
| `selection` | changes which tab a pane shows            |
| `opening`   | adds a tab, a pane, a layout, or a window |
| `questions` | asks the user something                   |

Each kind holds 6 turns and refills one turn every 10 seconds. The four bursts sum to 24, and the steady rates sum to 24
takings a minute. A budget is kept in memory only. A relaunch starts every budget full.

Each command spends one turn of the kind of its main effect, however much that effect makes. A command that spends
nothing is never refused.

| Kind        | Commands that spend it                                                                                         |
| ----------- | -------------------------------------------------------------------------------------------------------------- |
| `keyboard`  | The browser's `click`, `scroll`, `press-key`, and `type-text`, when they move the keyboard to the tab. The browser's `navigate`, when the load moves the keyboard to a page that did not hold it |
| `selection` | The browser's `select`, when it shows another tab. `zoom-pane` and `unzoom-pane`, when they change which panes the window shows |
| `opening`   | A tab the page opens in answer to the browser's `click`, `scroll`, `press-key`, or `type-text`, or in answer to a call that gives the page user activation: `run-gesture-script`, `evaluate-on-frame` with `:gesture`, `send-raw` with `emulateUserGesture`, and `run-script` where it also needs `browser-input`. A page that such an input or call puts into fullscreen, for each entry. The browser's `open`, `open-pane`, `open-tab`, `open-file`, `request-layout`, `open-window`, and `place-window`, when it moves the window. An exec driver's layout. `uniterm open`, under a terminal session's allowance to open files. A Launch Services open from an app the user allowed for its session |
| `questions` | `open-form`, the `ask-*` functions, `uniterm ask`, and the browser's `save-tabs`, once its panel shows             |

- Input or `navigate` to a tab that already holds the keyboard spends nothing. So does `select` of the tab already
  shown, a `zoom-pane` of a pane already zoomed, and a `place-window` that finds the window where it belongs.
- A browser `open` spends one `opening` turn and no `keyboard` turn, although it moves the keyboard to the address
  field.
- A page that a program's input put into fullscreen spends one `opening` turn each time it enters, unlike tabs, which
  an input command pays for once. A double click that enters twice spends two. See "Input".
- A command spends a turn only once its move has happened. A command refused before any effect, such as for a bad
  argument, a tab the program does not own, a tab that is not selected, or a focus move AppKit refuses, spends nothing.
  A layout is checked before it is staged, and spends in the turn that publishes it, so a layout refused while it waits
  spends nothing.
- The first ask after the user submitted the requester's last form spends nothing. An ask after a cancel, a dismissal,
  an end the program caused, or a discard of a form still open spends a `questions` turn. One submission covers one ask.
  In a terminal session, the credit carries from one `uniterm ask` command to the next.
- One command spends one turn, however many tabs, panes, or windows it makes. `uniterm open` takes at most 256 paths and
  a layout at most 16 panes, which bound the size of one command. To open many paths, name them in one command:
  `uniterm open a b c` spends one `opening` turn.
- An open the user allowed by answering a question spends nothing. Neither does an open from Finder or another of
  Apple's openers, and neither does an open that the session's or the sender's own guards refuse.
- A command past its budget is refused at once, and nothing runs. It is never held until the budget refills.

The refusal reads the same everywhere. It is `rate-limited` on the wire, as a failure kind and as the exec wire's error
code, and `:rate-limited` in Janet. Its message names the kind and says the budget refills over time:

> This program is out of keyboard turns. Its budget refills over time, one turn every 10 seconds, so try again later.

A Janet script that catches the failure matches `:kind`:

```janet
(def [ok failure] (protect (uniterm/send-command tab :browser 0 :press-key {:key "a"})))

(when (and (not ok) (= (failure :kind) :rate-limited))
  (ev/sleep 10))
```

The first refusal in a stretch posts one status line from uniterm, in the window where the program acts. A stretch ends
when the kind's budget is whole again. The line names the program and the kind, and says where to revoke the program:

> deploy is out of keyboard turns. Its budget refills over time, one turn every 10 seconds. Revoke it from the pane's
> control badge to stop it.

A terminal session's allowance to open files has no program to revoke, so its line names the session's pane:

> Terminal session in Pane 3 is out of opening turns. Its budget refills over time, one turn every 10 seconds. Stopping
> the loop or ending the session in that pane ends the opens.

An app that opens files through Launch Services has no pane and no badge, so its line says how to end its allowance. It
is keyed by the sending app, and its budget ends with the app:

> Launcher is out of opening turns. Its budget refills over time, one turn every 10 seconds. Quitting Launcher ends its
> allowance to open files.

`uniterm open` past its budget is refused in its reply, and nothing is queued. It prints the app's text, which ends with
the form that opens many paths for one turn, and exits 80. `uniterm ask` exits 80 for the same refusal. No other
outcome of either command exits 80, and `uniterm ask` keeps 75 for a pane that holds as many forms as it may. An older
`uniterm open` treats the new answer as a failure and never as success.

`uniterm open` is also refused as busy while 16 program opens already wait or run in uniterm. The count holds every
allowed `uniterm open` and every allowed open from another app, until it has run. The refusal comes before any
question, and it spends no turn. The command prints "Too many requests wait for you in uniterm. Try again later." and exits 77, the
status of every other refusal, such as one you denied. An open you have just allowed is never refused this way, since
it already waited on your answer.

`open-pane`, `open-tab`, and `open-file` raise a struct of `:kind` and `:message` on every failure, as `send-command`
does.

## The Functions

| Function             | Takes                                 | Answers                                          |
| -------------------- | ------------------------------------- | ------------------------------------------------ |
| `list-windows`       | Nothing                               | The program's own window, with its pane identity, then the window it opened |
| `list-panes`         | A window identity                     | The panes it may address                         |
| `zoom-pane`          | A pane identity                       | The outcome, and the zoom                        |
| `unzoom-pane`        | A pane identity                       | The outcome                                      |
| `open-window`        | A layout                              | The outcome, and the new window with its panes   |
| `place-window`       | Nothing                               | The outcome                                      |
| `adopt-group`        | Nothing                               | The outcome, and the members when allowed        |
| `set-menu-bar-icon`  | A struct of `:symbol`, and `:tint`    | The outcome: `shown` or `held`                   |
| `remove-menu-bar-icon` | Nothing                             | The outcome: `removed` or `none`                 |
| `set-menu-bar-menu`  | A list of elements                    | The outcome: `replaced`                          |
| `find-tabs`          | An optional query                     | Tab results                                      |
| `find-panes`         | An optional query                     | Pane results                                     |
| `open-pane`          | A kind, and a pane identity or `:own-window` | The new pane and its first tab           |
| `open-tab`           | A pane identity                       | The new tab                                      |
| `open-file`          | An absolute path, and an optional `:pane` identity | The outcome, and the tab or new pane it opened |
| `send`               | A tab identity, a name, content       | The pane and tab it filled                       |
| `send-command`       | A tab identity, or a pane identity for an applet with one tab, and the command | The applet's reply |
| `request-layout`     | A pane identity, and a layout         | The panes of the layout                          |
| `open-form`          | A form                                | The form's handle, and its pane and tab          |
| `capture`            | A tab or pane identity, and `:of`     | A handle, the PNG's size, and whether it was cut |
| `read-capture`       | A handle, and a byte offset           | A chunk of the PNG, and its offset               |
| `discard-capture`    | A handle                              | Nothing                                          |
| `input-text`         | Nothing                               | The text of the run's input file                 |
| `input-folder`       | Nothing                               | The canonical folder of the run's input file     |
| `input-kind`         | Nothing                               | `:text`, `:pdf`, or `:folder`                    |
| `input-name`         | Nothing                               | The canonical base name of the input             |
| `input-pages`        | Nothing                               | A PDF input's page count and outline titles      |
| `input-images`       | Nothing                               | A folder input's image names                     |
| `read-command-events` | A cursor, and a timeout in milliseconds | The command events, a cursor, and a drop count |
| `command-events`     | Nothing                               | A reader that holds its own cursor               |
| `next-command`       | A reader, and an optional timeout     | The next command event, or nil on timeout        |
| `each-command`       | A reader, handlers, and an optional stop | `:stopped`                                    |

## The Input File

A script file that declares `{:kind :input-file}` takes one input file. It is the first argument after the script's
file: `uniterm run slides.janet deck.md --start 3`. Everything after it is the script's own.

- The command reads the file with your own access before the script runs, and the script gets its text from
  `input-text`. The script gets no file access of its own.
- The command refuses a missing file, a FIFO, a socket, a device, a path under `/dev`, the root folder, a text file
  over 8 MiB, and text that is not UTF-8. It also refuses an argument that starts with `-` in the input position.
  Nothing is shown for approval first.
- The kind of input follows the canonical name, after every link is resolved. A folder is a `:folder` input. A regular
  file whose name ends in `.pdf`, in any letter case, is a `:pdf` input. Any other regular file is `:text`. A link
  named `deck.pdf` that points at `notes.txt` is text, and one named `deck.txt` that points at `deck.pdf` is a PDF.
  `input-kind` returns the keyword, and `input-name` returns the canonical base name, with no directory part.
- A PDF input is not read by the command or by uniterm. The command opens it with your own access and passes the open
  file to the sandboxed document reader, which returns the page count and the outline. `input-pages` returns
  `{:count n :titles {page title}}`. A page with no outline entry has no title, and the first title that leads to a
  page wins. A titled page is listed by it in Go to Slide, and an untitled page by its number. A locked PDF, one that
  is not a PDF, and one over the viewer's size cap end the run after approval with a message, and the script never
  starts.
- A folder input is listed by the command. `input-images` returns a tuple of names in natural order, where digit runs
  compare by value and letter case does not decide. The list skips names that start with a dot, such as AppleDouble
  `._slide1.png` files, subfolders, and anything that is not a regular file, even with an image extension. A link is
  listed when it resolves to a regular image file inside the folder, outside the protected places the sheet leaves
  out. A name that is not UTF-8 or holds a control character is left out. A `.pdf` in a folder is not listed. The
  image extensions are png, jpg, jpeg, gif, webp, heic, tif, tiff, and bmp.
- The limits are 5000 pages, 5000 images, and 50000 folder entries looked at. An outline title is cut at 240 bytes, and
  the outline as a whole stays within 60000 bytes, counting 6 bytes for each title. Past a limit the run ends with a
  message that names it, before the script starts. The outline travels in one message, so an outline over its budget
  ends the run. Splitting it across messages is a later change.
- The outline walk has two more bounds. It follows at most 32 levels of nesting and 20000 entries, and a PDF past
  either ends the run with a message that names it. A looping outline ends at the entry bound. Named destinations are
  read once, from at most 2000 name tree nodes and 20000 pairs. A name past those bounds resolves to nothing, so its
  page lists by number and the deck still opens.
- `input-text` raises for a PDF or a folder input, and names the kind. `input-pages` and `input-images` raise for any
  other kind. Check `input-kind` first.
- `input-folder` returns the folder of the file's canonical path, with every link resolved, or the input folder itself
  for a folder input. The approval sheet names it.
  Allowing the run lets the text viewer show images and PDF pages from that folder, in panes the run controls. It
  grants no path read. Allow Once and Allow for This Run grant it for that run only.
- Trust This Version and Trust This Identity remember the folder as the command was given it, with its links, per
  "Remembered Folders and Links". A later run of that file on the same folder, or a folder inside it, starts with no
  sheet. A run on any other folder asks. A remembered `~` does not cover a deck under
  `~/Documents`, or under any other place macOS guards. Names compare by the folder's own volume rule. On a
  case-insensitive volume, the default, a different case spelling of the same folder is covered. On a case-sensitive
  volume the folder asks again.
- While the folder or the user's home could not be checked, no remembered folder covers the run. The sheet says which,
  and offers no trust choice. The next run looks again.
- A remembered folder records which protected places inside it the sheet left out. A uniterm that does not know one of
  those places asks again for that folder. A place added to the list later is left out at once.
- One approval holds at most 32 folders. A folder that covers folders already held replaces them. Past the cap the
  remember is refused with a message, and Allow Once and Allow for This Run still work. The Controllers & Permissions
  window lists each remembered folder under its approval, and revoking the approval ends the folder's grant in every
  live run it admitted.
- A run with no input file raises an error from any of the input functions. The error says whether to declare
  `input-file`, to move out of a package, or to use a declared file.
- A package's `controller.json` cannot declare `input-file`, and no declaration may name the folder kind.

## Commands

A script file declares commands the user invokes from the command palette. The script reads each invocation as an
event and acts on it. A key may be bound to a command too. See "Keys" below.

```janet
(declare-permissions {:id "dev.example.presenter" :name "Presenter"}
  {:kind :pane-control}
  {:kind :controller-commands
   :commands [{:name :next-slide :title "Next Slide" :keys [:right :page-down]}
              {:name :previous-slide :title "Previous Slide" :keys [:left :page-up]}]})
```

- `:controller-commands` is a power of its own, and it needs `:pane-control`. A declaration of the first without the
  second is refused, and the error says to add pane control.
- A command has a `:name`, a keyword, and a `:title`, a string. It may have `:keys`, a list of keywords. A string where a
  keyword belongs, or a keyword where a string belongs, refuses the file. So does a name used twice, a key bound twice,
  and an unknown key.
- A declaration holds at most 32 commands, 10 keys on one command, and 64 keys in all. A name is at most 64 bytes of
  lowercase letters, digits, hyphens, and underscores. A title is at most 80 bytes with no control character.
- A package's `controller.json` cannot declare commands, and the error says so. A program that talks to the socket
  directly cannot either.
- The approval sheet lists each command with its name, its title, and its keys. Under Trust This Identity, a signed version
  that takes a key the approval does not hold asks again, and the sheet lists the new keys. A version that takes the same
  keys, fewer keys, or the same key spelled another way runs with no sheet. Titles, names, and which command a key
  triggers never ask again. Approving more keys folds them into the one approval.

A key is one keyword. Its modifiers come first, in the order `cmd`, `ctrl`, `opt`, `shift`, each followed by a hyphen. A
letter, a digit, and `- = . /` spell themselves, so `:cmd--` is Command-Minus and `:cmd-shift-g` is Command-Shift-G. Any
other key has a name: `:space`, `:return`, `:enter`, `:tab`, `:escape`, `:delete`, `:forward-delete`, `:insert`, `:up`,
`:down`, `:left`, `:right`, `:home`, `:end`, `:page-up`, `:page-down`, `:f1` to `:f20`, `:left-bracket`,
`:right-bracket`, `:left-paren`, `:right-paren`, `:left-brace`, `:right-brace`, `:comma`, `:semicolon`, `:quote`,
`:double-quote`, `:backtick`, `:tilde`, `:backslash`, `:pipe`, and `:hash`. The reader also takes `command`, `control`,
`option`, and `alt` for a modifier, in any order, and a capital letter for Shift with the letter. Two spellings of one
key are one key. The approval keeps the canonical spelling.

The palette lists a controller's commands only when it opens from the content of a pane the controller owns, and that is
not disconnected. A find field, a sheet, and any pane the controller does not own never list them. Each row shows the
title the controller wrote, cleaned and cut as a tab's details are, with the word Controller on its right and the
controller's name beside it. A search for the name finds the rows, and ranks them below a title match.

### Keys

A key reaches the controller only while all of these hold, and the key never reaches the pane then.

- The keyboard is in the content of a pane the controller owns, and the pane is not disconnected. A pane the user split
  off inside the group's area, the controller's own source terminal, and every other pane keep their keys.
- The pane's body opts in, which means it never takes typed text. The text viewer's Markdown page opts in. Its PDF and
  text bodies, its message bodies, a terminal, a REPL, and a browser never do. A find field, the contents sidebar, a
  sheet, and the command palette never give a key either.
- When the pane holds several tabs, the tab it shows is one the controller reaches. A tab the user opened is reached. A
  tab another program owns is not, and its page gives no key to this controller.
- No other owner holds the key. The order is uniterm's own keys, then the user's remaps, then the pane's applet keys,
  then the controller's, then the view. An applet key holds even while its menu item is disabled, such as Reload on a
  page with no file. A user who remaps the applet's item off the key frees it.

When a controller's key loses, uniterm tells the user once for each key in a run. The message names the controller, the
command, the key, and who holds it. The user can remap that command to free the key, or revoke the controller from the
pane's badge. A controller that binds `:cmd-w`, `:cmd-q`, or any other key of uniterm's loses it the same way, and
the command stays in the palette.

A pane where the keys are live shows it on its control badge. The badge takes a keyboard symbol and its accessibility
value says the controller is taking keys. The badge's menu lists the controller's commands with the word Controller and
their keys, at most eight, and counts the rest. It keeps Revoke All Controllers. The keys show only on hover and in the
menu, so a pane that is projected shows no list of them.

A key that a user holds down records one event for each repeat. A buffer of 256 events drops the oldest, and
`next-command` raises when it did. A letter the user types for a PDF form field reaches the controller once a program
swaps the PDF for Markdown, as it does after the user's own swap, since a key is judged when it arrives.

### Reading the events

`(uniterm/command-events)` returns a reader that starts from now, so make it before the user can invoke anything. It
holds its own cursor, so two readers never take each other's events.

- `(uniterm/next-command reader &opt timeout)` returns the next event as
  `{:name :next-slide :pane id :window id :input :palette}`, or nil when the timeout passes. `:window` is the identity of
  the window the user invoked the command in. A command from a key or the palette of a second window names that window,
  so a program that opened one can tell which window the user was in. `:input` is `:palette`, or the canonical spelling
  of the key that triggered it, such as `:right` or `:cmd-shift-g`, or `:menu-bar` for a choice in the menu bar
  drop-down. A menu bar event has no `:pane` and no `:window`, and a choice of a group or list entry has a `:value`. The
  timeout is in milliseconds. With none, it waits for an event.
- `(uniterm/each-command reader handlers &opt stop)` calls the handler for each event until it stops. The handlers are a
  struct from a command name to a function of the event. An event with no handler is skipped. A handler key that names
  no declared command raises `:bad-argument` before anything is read. The loop stops after a handler returns `:stop`,
  and after the event the stop rule names. The rule is a command name, a tuple or array of names, or a function of the
  event that returns true. It returns `:stopped`.
- The app keeps the last 256 events of a run and drops the oldest. When events were dropped before the next one was read,
  `next-command` raises a struct of `:kind :dropped` and `:dropped`, the count. The reader has already moved past the
  drop, and holds the events that came after it, so the next call returns the next event and does not raise again.
- `(uniterm/read-command-events cursor timeout)` is the raw read. It returns
  `{:events [...] :cursor n :dropped n :commands [...]}`. A cursor of nil answers at once with the newest cursor and no
  events. Any other cursor is one an earlier reply gave. The timeout is 0 to 30000 milliseconds. A reply holds at most 64
  events, and its cursor moves only past those. Reading changes nothing, so a lost reply loses nothing. A cursor past the
  newest event, or from another run, raises `:bad-argument`.
- A read fails as `:ended` when the run ends, you revoke it, its source session ends, its source window closes, or the
  script loses the power to declare commands. It fails at once, and returns no events.
- Ctrl-C ends a script that waits in `next-command`, and tells the app to drop the read, so a connection that goes on,
  such as a REPL, keeps its slot.

## Viewer Tabs

The text, image, and map viewers take an `open` command. It reads a file the program names, inside the read scope its
run holds, and shows it in a tab the program owns. The data viewer takes no `open`, and `send` fills it.

- `(uniterm/send-command pane :text-viewer 0 :open {:path "/Users/me/notes/a.md"})` answers with the new tab's
  `:tab-id`, `:pane-id`, and `:window-id`. The image viewer opens an image or a folder of images. The map viewer opens
  a GeoJSON file. The path is read through the host and never reaches the viewer as text.
- A viewer holds one file per tab, and all four viewers hold several tabs. The `open` of the text, image, and map
  viewers adds the file as a new tab beside the ones the pane shows, owned by the opener, and selects it. A pane that
  shows no file gives its empty tab to the file, with a new identity. The program changes what a tab shows with `send`
  to that tab. The image viewer's `show`, `next`, `previous`, `first`, `last`, `zoom`, and `wait` name a tab as `send`
  does, act on that tab, and never select it.
- `open` spends an `opening` turn of the program's budget, so a program past it is refused with `rate-limited`.
- A program reaches only the tabs it owns. A viewer's tabs belong to the program that made the pane. A tab the user
  opens belongs to the user. Giving a group to a controller hands the controller every tab the members hold then.
  Reclaiming a group for a controller does the same. Enabling or running a pane hands over nothing. A terminal, browser,
  or File Explorer member hands over only the tabs the group's controller opened. See
  [Adopting a Restored Group](#adopting-a-restored-group). A tab the user adds
  later stays the user's. Reopening a closed tab makes it the user's.
- `send` and every viewer command name a tab. A command that names none is refused with `bad-argument`, and one that
  names a tab the viewer does not hold is refused with `not-found`.
- A file sent to a tab is kept for that tab. A second send into one tab never deletes a file another tab reads. The
  file goes when its tab closes.
- The text viewer's `show-markdown` replaces what the tab it names shows, and never selects that tab. A tab the user
  does not see still renders the text, and the viewer reports the load as settled once the page has drawn it.
- A handle belongs to the tab it was made for. `wait` with a tab and another tab's handle is refused with `not-found`.
  A tab holds at most 32 handles at once, and a closed tab ends its own.
- A program may not read the title of a tab whose file lies outside its read scope. `list-panes` and `find-tabs` give
  such a tab an empty title, and so does a pane list for the pane's own title while that tab is selected.
- A pane that shows no file, such as a terminal, follows the same read scope by the directory it reports, and each of
  its tabs by its own. A terminal that started in a folder outside the scope therefore tells the program neither the
  folder nor its titles, however it came to start there.
- A tab is judged by the files it really read, with links followed. A text, map, or data viewer tab, or an image
  viewer tab on a folder, that read a file outside the scope through a link stays hidden for that path. A text, map,
  or image viewer tab stays hidden after a file in the scope is put back there. A data viewer tab is told again once
  another load of the path replaces its table, since the old rows are gone then. A change of sheet is not such a load.
- For a single image, the title in `list-panes` and `find-tabs` follows the tab's path and the folder the viewer
  listed. Captures, events, and results follow the file shown.
- A File Explorer tab follows the same read scope, by the folder it shows. Its tab bar may title a tab with more of its
  path, to tell two folders of one name apart. A program is told the folder's own name, and a `find-tabs` title query
  matches that name only.

## Text Viewer Slides

`show-markdown` on a text viewer takes an optional `style` argument. Its one value is `"slide"`:
`(send :show-markdown {:text "# Q3\n\n- Up\n" :style "slide"})`. Any other value is refused before the pane changes.

- The slide style sizes type from the pane. The base size is the smaller of a fraction of the pane's width and of its
  height. It never goes below the document style's 15px. Padding and spacing scale with it, and the slide has no column
  cap.
- A slide too long for the pane shrinks until it fits. A code line or a table wider than the pane counts as too long.
  At the smallest size a slide that still does not fit scrolls by trackpad or mouse, and a cue at the foot says that
  more follows. The viewer reports nothing about this. The arrow keys step slides, so a slide's fit never needs a
  key.
- The style belongs to the text sent with it. Send it with every slide. A `show-markdown` without it, and a document the
  user opens, show in the document style, even in a pane that showed a slide. A pane keeps the slide style after the
  controller ends, still showing the last slide.
- `scroll` and `find` are refused on a slide, before they act. No reply about a slide carries an anchor.
- The style is not in the saved layout. A slide that Reload shows again after the page's process ends, and one an undo
  reopens within the launch, keep it. A relaunch restores no content a program sent.
- The viewer's schema stays at 0.0. A viewer that does not know `style` refuses it by name, so a script that sends it
  to an older uniterm fails at once.

### Slide images

`show-markdown` also takes `base-folder`, with the slide style. A slide's relative images load from that folder:
`(send :show-markdown {:text "# Q3\n\n![chart](chart.png)\n" :style "slide" :base-folder (uniterm/input-folder)})`.

- The folder must lie inside the input file's folder that the run holds. Pass `uniterm/input-folder`, or a folder
  below it. A run with no input file, a folder outside it, a folder inside a protected place the approval left out, and
  a base folder sent without `style` are refused before the pane changes.
- The check reads no disk. A folder inside the input folder that does not exist is accepted, and its images show their
  alt text.
- Every image path stays inside the input folder. A `..` or a link that leaves it shows alt text. A protected place
  inside it, such as `~/Documents` under a granted `~`, shows alt text too.
- A missing image, a refused path, and a file that does not decode as an image all show the same alt text. Nothing in
  a reply says which images exist, so `scroll` and `find` stay refused on a slide.
  A script that also holds `pane-capture` can capture the pane after it shows an image. The capture tells it whether
  the image exists and what it looks like.
- Remote, root-relative, and data-URI images stay refused.
- An image that names a `.pdf`, in any letter case, shows one page of it. `![](talk.pdf#page=3)` shows page 3, and no
  fragment shows page 1. The fragment follows RFC 8118, so `page` counts wherever it sits: `#zoom=50&page=3` shows page
  3, and other keys are ignored. A page that is zero, not a number, or past the end of the file, a PDF that does not
  parse, and a PDF that asks for a password all show alt text. A PDF outside the input folder shows alt text, like any
  other image.
- A page is drawn by the document helper, in the sandbox, at the size of the pane in device pixels. It is drawn again
  when the pane resizes or the window moves to a display of another scale. A page draws at most 8192 pixels on a side
  and 16 million in all. At most 2 pages draw at a time across the slide on show and the one being prepared, and the
  rest wait. A draw ends with its slide: a step, a reload, a new slide, or closing the pane ends its helper.
- A Markdown file the user opens shows a PDF page the same way. The PDF may lie anywhere the document's images may,
  which is anywhere on the file's volume. So a PDF above the file's folder shows. Markdown sent with no `base-folder`
  has no folder, so its page references show alt text.
- The grant lasts as long as the run. Once the run ends, or the user revokes it, a slide that renders again reads no
  image. That covers Reload after the page's process ends, and a slide an undo reopens.
- An image loads when the slide shows, even below the fold. A slide that grows when an image arrives shrinks to fit
  again. The reply to `show-markdown` never waits for an image.
- A slide runs at most 4 image reads at a time, and the rest wait. Images past 64 MiB served for one slide show as
  missing ones.
- `base-folder` is one more optional argument at schema 0.0. A viewer that does not know it refuses it by name.

## A Sample Controller

`examples/presenter/presenter.janet` is a presenter for a Markdown deck. It is a declared script file that uses the
input file, pane control, pane zoom, window opening, window placement, and commands. It shows each slide in a text viewer
beside its terminal. The app does not bundle it. Run it with
`uniterm run examples/presenter/presenter.janet examples/presenter/deck.md`.

- The input may be a PDF or a folder of images instead. `uniterm run presenter.janet talk.pdf` shows one slide per
  page, titled in Go to Slide by the page's outline entry when the PDF has one. `uniterm run presenter.janet pngs/`
  shows one slide per image in natural name order, with the name as the alt text. A PDF that is locked or not a PDF ends
  the run after approval with a message, and no pane opens. The limits are in "The Input File".
- Enable remote control on the terminal first, with File, Enable Remote Control. The presenter opens its slide pane from
  that terminal. Once the first slide shows, the terminal may be disconnected again.
- The slide pane takes focus. Right, Down, Page Down, and Space step forward. Left, Up, and Page Up step back. The
  palette has Next Slide, Previous Slide, Zoom Slide, and Stop Presentation.
- Go to Slide takes the digit keys. Type a number and press Return to jump. The status bar shows the number as it
  grows. Escape, a step key, or five seconds without a digit clears it. A number out of range leaves the slide and says
  the range. Home and End show the first and last slide.
- Go to Slide from the palette shows an index of slide numbers and titles, twelve to a page. A title is the slide's first
  heading, and a slide with none lists by number. Up and Down move the highlight, the page keys turn the page, Return
  jumps to the highlighted slide, and Escape closes the index. With a notes window open, the index and the typed number
  show there. Without one, the index shows in the slide pane. On a layout whose digit row needs Shift, such as AZERTY,
  numbers typed on the digit row do not reach the presenter. Digits on a numeric keypad need no Shift and do reach it.
  Without a keypad, the index is the way to jump.
- Zoom Slide, bound to Z, makes the slide pane fill its window, and the same command ends the zoom. A zoom the user or
  another program started is the user's to end with Zoom Pane.
- With exactly two separate displays, the presenter moves its own window to the audience display with `place-window`.
  When the deck has speaker notes, it opens a notes window on the primary display with `open-window` and shows each
  slide's notes there. With one display, mirrored displays, or no clear audience display, the presenter opens no notes
  window and says why when the deck has notes.
- If the slide pane closes or moves out of its window, the presentation ends with one message. If the notes pane does,
  the presenter says so once and the slides keep stepping. If the terminal that runs the presenter moves out of its
  window, uniterm revokes the run and the presenter ends.
- A line of exactly `---` after a blank line ends a slide. The file's header explains the rest of the deck format.
- Images load only from inside the deck's folder.

## Captures

`capture` takes an image of a tab or a pane as a PNG. It needs the `pane-capture` permission and pane control.

- `:of` is `:tab`, the default, `:pane`, or `:full-page`. A tab or full-page capture names a tab identity, or `:own-tab`.
  A pane capture names a pane identity and no tab. Naming the wrong kind of place is refused by name.
- The call waits until the image is ready, for at most ten seconds. The user sees the pane as pending and may cancel it.
- An image shows only tabs the program opened and the tab it runs in. A pane capture also shows every title in the tab
  bar, so each of them must be the program's own. A refusal for this carries the reason `outside-tab-scope`.
- A capture of a viewer pane shows the tab bar's titles only for tabs the program may read. The title of a tab whose
  file lies outside the program's read scope is drawn blank, and the capture is not refused for it.
- An image shows a file of the user's only where the program's read scope holds the file. Otherwise the capture is
  refused with `outside-read-scope`. That includes a map that shows such a file, since the map's region is fitted to the
  file's pins and shows the file's extent. A map with no file captures whole. It shows the pins the pane holds, the user's and any program's, since both edit the same unsaved document.
- A capture of a document is also refused with `outside-read-scope` once it has shown an image or a PDF page from a
  file outside the scope. The refusal stays for that document's path in that tab. The user still sees the image, and
  the program may still read the document's text and title.
- A failure raises a struct of `:kind` and `:message`. A failure of the capture itself begins its message with the
  reason, such as `outside-tab-scope:`, which is a published name that programs may switch on.
- A browser page whose content process waits on a dialog fails at once with `page-blocked`. That is a page under its
  own dialog, or a page that shares its process with another tab's waiting dialog, such as a pop-up whose opener waits
  in `alert()`. The message names the waiting tab when it is in the same pane, and says only that it is in another pane
  otherwise. The notice the user reads of the failure names the tab either way.
- `read-capture` returns chunks of at most 48 KiB. A chunk may be shorter, so the next offset is the offset plus the
  length of `:data`. An empty chunk ends the image. A read does not free the handle. A tab holds 16 handles, so
  `discard-capture` the ones already read. A pane close, the program's end, and its revocation free the rest.

## Browser

A browser pane is driven with `send-command` on a tab the program opened, and the `uniterm/browser` module's helpers
send those commands for you. Every command needs pane control of the tab, and the table of each part names the one
further permission it needs.

- **Ownership.** A program acts only on tabs it opened. `open` makes a tab, selects it, and answers with its identity.
  The other commands name a tab by that identity. A tab the user opened, or another program did, is refused with
  `not-owned`. The run's end and a revocation end the program's hold on its tabs. The save commands are the exception.
  See [Saving Tabs](#saving-tabs).
- **Tab commands.** `open`, `navigate`, `reload`, `back`, `forward`, and `select` need `browser-navigation`. `read`
  answers with a tab's address and title and needs `browser-read`.
- **Events.** A tab keeps a bounded buffer of page events, and a reader takes them past a cursor. Each kind needs the
  permission whose data it shows: `browser-read` for navigation, redirect, process-loss, and frame events,
  `browser-script` for dialog, frame, and script-finished events, `pane-capture` for capture-finished,
  `browser-cookies` for cookies-finished, `browser-network-read` for resource-loaded, network-request,
  network-response, network-finished, network-watch, and body-finished, `browser-console` for console-message,
  uncaught-exception, and console-watch, `browser-debug` for debugger-paused, debugger-resumed, and debugger, and
  `browser-network-control` for network-intercepted and network-control. A reader never sees a kind its program's
  permissions hide.
- **Results.** A command that finishes later answers at once with a handle, and its result is read under the handle
  with `read-result` in chunks of at most 48 KiB. A tab holds 16 handles at once, pending or done, and the next is
  refused with `busy`. One result is at most 16 MiB, and one program's results together at most 32 MiB. A result over a
  cap reads as an error. `discard-result` frees a handle, and the run's end, a revocation, and a pane close free the
  rest. A read needs the permission of the command that made the handle.
- **Needs.** Each table below has a Needs column. It names the permission beyond pane control.

### Capabilities

`capabilities` needs no browser permission. It answers with the features this build has, keyed by name, such as
`browser/events`. A name that is absent is not available, and a command whose capability is off fails with `failed`.
`(browser/capabilities pane)` returns the set, and reads `:bad-argument` from an older uniterm as empty. A name joins
the set only once its command works.

### Events and Frames

| Command       | Needs                                                          | Helper                                      |
| ------------- | -------------------------------------------------------------- | ------------------------------------------- |
| `next-events` | `browser-read`, or any permission that shows an event kind     | `(browser/events pane tab)` and the waits   |
| `list-frames` | `browser-read` or `browser-script`                             | `send-command` only                         |

- `next-events` takes a cursor and a timeout. With no cursor it answers at once with the newest position, and with
  `"changed"`, the number of the tab's latest change of control, when it has one. With one it answers when an event is
  waiting, and otherwise after the timeout. Besides it, only `next-raw-events` and `wait-save` wait.
- A change of the pane's control, such as the user's Disconnect and Enable, ends a controller's run state. The change takes
  a number in the events' numbering, and a cursor below it, and a waiter at the change, are refused as `ended`. The text
  names the change of control and its number, also when the cursor was caught up and nothing was dropped. A cursor equal
  to the number reads the events kept after the change. The helpers raise `:ended` for it, with `:change`, the number,
  read with a call that has no cursor. A failure of the raw wire carries no extra field, so a program that talks to the
  socket reads the number the same way, with a `next-events` call that has no cursor. Make a new reader after it.
- `(browser/events pane tab &named :cursor)` makes a reader. Make it before the action whose events matter, or pass the
  cursor `open` answered with to see the load. `wait-for` waits for one kind, and `each-event` calls a handler for each
  event. Each takes a deadline in milliseconds, and raises `:timeout`, `:hidden-kind` when the program cannot see the
  kind, `:dialog` when a dialog opens with no `:on-dialog` handler, `:dropped` when events were lost, and `:ended` when
  a change of control ended the reader.
- A tab keeps 256 events. A full buffer drops its oldest, and the next read says how many were dropped. A reply carries at
  most 64 events.
- `list-frames` answers with the frames of the page now shown, each with its ID, origin, and parent.

### Scripts and Results

| Command          | Needs                                                           | Helper                                   |
| ---------------- | --------------------------------------------------------------- | ---------------------------------------- |
| `run-script`     | `browser-script`                                                | `(browser/run-script tab source ...)`    |
| `read-result`    | `browser-script`, `browser-cookies`, or `pane-capture`          | the `await-` helpers                     |
| `discard-result` | `browser-script`, `browser-cookies`, or `pane-capture`          | the `await-` helpers                     |

- `run-script` runs JavaScript as the body of an async function and answers with a handle. The source is at most 16 KiB.
  Named `arguments` bind as variables. `frame` names a frame from `list-frames`. `world` is `isolated`, the default, or
  `page`. A script can read and change anything the page shows, signed in as the user. The page sees no user
  activation from it. Where uniterm cannot guarantee that, `run-script` also needs `browser-input`. The script then
  gives the page the activation, and a tab the page opens in answer spends an `opening` turn, as for input.
  A page-world run keeps its outcome in a closure on the page's `window` until uniterm reads it. The page can see that
  the closure exists by its random name. It cannot read the outcome or replace it, and an isolated-world run is out of
  the page's reach. A page that patched a JavaScript builtin before the run started can still watch the script as it
  runs, as it could under WebKit's own call. An exception's `line` is always 0, as WebKit reports it.
- `(browser/await-result reader handle deadline)` waits for the `script-finished` event, reads every chunk, and returns
  the value. The text is read as one form and never evaluated. A script that threw raises `:script` with the error.
  The helper discards the handle on every way out.

### Dialogs

`answer-dialog` needs `browser-script`. It answers an alert, a confirmation, or a prompt that a tab the program opened
raised, by the ID in its `dialog-opened` event, with `accept` or `dismiss` and optional prompt text. The user sees the
dialog as well, and the first answer wins. There is no helper. Use `send-command`.

### Injections

`inject-script` and `remove-injection` need `browser-script`. An injection runs a script at document `start` or `end`, in
the `main` frame or `all` frames, on loads that start after the reply. A tab holds 16. It lasts until it is removed, the
run ends, or the grant is revoked. There is no helper. Use `send-command`.

### PDF, Find, and Page Settings

| Command             | Needs                | Helper                               | Answers                                 |
| ------------------- | -------------------- | ------------------------------------ | --------------------------------------- |
| `pdf`               | `pane-capture`       | `(browser/pdf tab)`                  | A handle                                |
| `find`              | `pane-capture`       | `(browser/find-text tab text ...)`   | A handle                                |
| `set-page-settings` | `browser-navigation` | `(browser/page-settings tab ...)`    | The settings now in force               |

- `pdf` writes the whole page as one PDF page. A page that claims a content size past the full page image limits is
  cut to its top left before WebKit is asked, and its `capture-finished` event carries `clamped`. `find` looks for text and answers whether a match was found. Each
  answers at once with a handle. The result is read under it with `read-result`, and a `capture-finished` event names
  the handle with its byte size. `capture-finished` is visible to a program that holds `pane-capture`, so a program with
  no browser read or script can call `next-events` for it.
- `(browser/await-find reader handle deadline)` takes a find handle and returns `{"match-found" true}` or
  `{"match-found" false}`. `(browser/await-bytes reader handle deadline)` takes a PDF handle and returns the document's
  bytes as a string, with no parsing. Each waits for `capture-finished`, raises `:hidden-kind` at once when the program
  cannot see it, and raises `:capture` with the error when the call failed. Both discard the handle on every way out.
  `await-result` stays for `run-script` handles.
- A PDF or find handle counts toward the tab's 16 handles and the per-result and per-run byte caps. A result over a cap
  reads as an error. Pane close, the program's end, and its revocation free the handle.
- A page whose content process waits on a dialog refuses both calls with `failed`, since WebKit answers only after the
  dialog is answered. That is a page under its own dialog, or a page that shares its process with another tab's waiting
  dialog, such as a pop-up whose opener waits in `alert()`. The message names the waiting tab when it is in the same
  pane, and says only that it is in another pane otherwise. A page process that ends fails a handle still waiting on it.
- `find` selects the match in the page and scrolls it into view, so it changes what the tab shows. A tab that is not
  selected is searched too. Repeated finds reveal any text the page holds, which the permission's sheet says.
- `set-page-settings` names at least one of `user-agent` (printable ASCII, up to 512 bytes, empty to restore the
  browser's own), `zoom` (0.25 to 5), and `print-media` (true to match print media queries). The settings apply to
  loads that start after the reply. They are never saved in the layout, and the run's end or a revocation restores the
  browser's own, before any rebuild of the tab.

### Cookies

| Command       | Needs             | Helper                                           | Answers  |
| ------------- | ----------------- | ------------------------------------------------ | -------- |
| `get-cookies` | `browser-cookies` | `(browser/get-cookies tab origin)`               | A handle |
| `set-cookie`  | `browser-cookies` | `(browser/set-cookie tab origin name value ...)` | A handle |

- The `origin` is an http or https address that a tab the program opened has loaded, by scheme, host, and port. Any other
  origin is refused with `not-owned`, and nothing is read or written. An origin only another program's tab or the
  user's tab has loaded is refused too. The check is on the call. A cookie itself is host-only and follows the
  browser's cookie rules, so one written from `http://localhost:3000` is sent to every port on that host, and to https
  there. Its isolation is the host's, not the origin's.
- `get-cookies` returns the cookies the origin sees, HttpOnly ones included. A cookie shows when its domain matches the
  origin's host and a secure cookie meets an https origin. A path is not matched. Each cookie has `name`, `value`,
  `domain`, `host-only`, `path`, `secure`, `http-only`, `same-site`, and `expires`. A session cookie has a null
  `expires`. A session cookie works outside uniterm.
- `set-cookie` takes `name` and `value`, and optionally `path`, `secure`, `http-only`, `same-site` (`lax` or `strict`),
  and `expires` in seconds since 1970. The cookie belongs to the origin's host alone. The browser never sends it to the
  host's subdomains or siblings. A `domain` argument is refused with `bad-argument`, even the host's own, since a cookie
  with a domain would reach hosts that no tab of the program loaded. A secure cookie needs an https origin. An `expires`
  in the past is refused, since it cannot remove a cookie. The platform cuts a life past about 400 days down to 400.
- Each call answers with a handle. A `cookies-finished` event names the handle, the command, and the byte size.
  `(browser/await-cookies reader handle deadline)` waits for it and returns the list, or the cookie as written. It
  raises `:hidden-kind` at once when the program cannot see the event, and `:cookies` when the call failed.
- A cookie handle counts toward the tab's 16 handles and the byte caps, and it is read under `browser-cookies` alone.
- The cookie store is the browser's own, shared with the user's tabs. A cookie a program writes stays after the run ends.
  There is no command to remove a cookie.

### Input

The page sees real input, as if the user made it. Pop-ups, clipboard writes, fullscreen, and sound, which pages allow
only after a user's act, are open to it. Input is one way to give a page user activation. `run-gesture-script`,
`evaluate-on-frame` with `:gesture`, and `send-raw` with `emulateUserGesture` give it too, and each needs
`browser-input` as well. So does `run-script` on a build where uniterm cannot run a script without activation. A
script that `run-script` runs on any other build carries none, so a page's `window.open` from it is blocked as it is
from the page's own script.

| Command     | Needs           | Helper                                              | Answers       |
| ----------- | --------------- | --------------------------------------------------- | ------------- |
| `click`     | `browser-input` | `(browser/click tab x y &named :count)`             | `{:events n}` |
| `scroll`    | `browser-input` | `(browser/scroll tab x y &named :delta-x :delta-y)` | `{:events n}` |
| `press-key` | `browser-input` | `(browser/press-key tab key &named :modifiers)`     | `{:events n}` |
| `type-text` | `browser-input` | `(browser/type-text tab text)`                      | `{:events n}` |

- Each call acts at once and answers with how many events it sent. Nothing waits and no handle is made.
- The tab must be the selected one. Another tab has no view on screen, so its call is refused with `failed`. Input never
  selects a tab. Use `select` first. A tab another program opened is refused with `not-owned`.
- `click` and `scroll` take a point in points from the top-left corner of the page, and the point must lie inside it.
  A point outside is refused with `bad-argument`. A `count` of 2 or 3 is a double or triple click. A positive `delta-y`
  scrolls down and a positive `delta-x` scrolls right, by up to 10000 points on each axis.
  WebKit drops a wheel that arrives before the page's first frame has been committed, and it gives no sign. The reply
  says the events were sent either way, so a script that scrolls right after a load may see nothing move. A page that
  has run a rendering update or two is past it.
- A move of the keyboard spends a turn of the `keyboard` budget. See [Budgets](#budgets). A call past the budget fails
  with `rate-limited`, sends nothing, and leaves the keyboard where it was.
- A click moves keyboard focus to the tab, as the user's click does. A scroll, a key press, or typed text sent to a tab
  that does not hold the keyboard takes it first. When the focus move fails, the call answers with `failed` and sends
  nothing.
- A page whose content process waits on a dialog never takes the keyboard. That is a page under its own dialog, or a
  page that shares its process with another tab's waiting dialog, such as a pop-up whose opener waits in `alert()`.
  A `click` or a `scroll` on such a page goes to it as the user's does and leaves the keyboard where it is. WebKit
  holds either while the page waits and delivers it once the dialog ends, a click with the user activation it gives.
  A scroll is still dropped when it arrives before the page's first committed frame, as above. A
  `press-key` or `type-text` answers with `failed` and sends nothing, as the user's keys reach no page then. The
  refusal says the page waits on its own dialog, or names the waiting tab when it is in the same pane. A tab in another
  pane is named only as being in another pane.
- `press-key` takes one character or a name: `enter`, `tab`, `escape`, `backspace`, `delete`, `space`, `left`, `right`,
  `up`, `down`, `home`, `end`, `page-up`, or `page-down`. `:modifiers` holds `:shift`, `:alt`, and `:control`.
- `type-text` types one key press per character, at most 512 characters. A newline is the enter key and a tab is the tab
  key. Another control character is refused.
- A command key is refused with `bad-argument`. A synthesized key never reaches a window key or the app menu, so Cmd-W
  and Cmd-T cannot close or open anything from a program.
- A Tab key press moves the keyboard to the next focusable element, as the user's Tab does. At the last one it may move
  to another pane of the same window.
- A click counts as the user's click for the browser's own gates. A link to another app and a download it starts go
  through as they do for the user.
- A tab the page opens in answer to a program's input spends one `opening` turn of the program's budget. That covers a
  click on a link that opens a new tab, and a page handler that calls `window.open`. One input command spends one turn,
  however many tabs the page opens for it. The input has already run by then, so a program past its budget gets no
  `:rate-limited` answer. The tab does not open, and the user sees the limit line.
- A call that gives the page activation without input does the same. `run-gesture-script`, `evaluate-on-frame` with
  `:gesture`, `send-raw` with `emulateUserGesture`, and `run-script` where it needs `browser-input` each mark the tab
  for the program when the script or command is sent, so a tab the page opens afterward spends one `opening` turn.
- A page enters fullscreen for a click of yours, and for a program's input. Each entry that answers a program's input
  spends one `opening` turn of the program's budget, and spends it again for every later entry, whatever else the
  input paid for. While the page's latest input is a program's and the program has no `opening` turn, the tab turns
  fullscreen off, so the page cannot enter, nothing shows, and the limit line posts once for the stretch. A page that
  asks and is refused for that reason spends nothing. The tab turns fullscreen on again at your next click or key press
  in the page, or when the program has a turn. It changes only while the page is out of fullscreen, so an entry paid
  with the last turn stays until you or the page ends it. The page keeps its fullscreen functions through the stretch.
  A load that replaces the page turns fullscreen on for itself, so the new page has the functions too. It does so only
  once the old page is seen to hold no user activation, and it uses up what the page holds. A page that is too busy to
  answer within a second, or one that never reported an input, loads its next page with no fullscreen functions.
  So does a load the system's version does not let uniterm check. A frame that loads during the stretch has none
  either. A reload after the stretch brings them back.
- Esc ends a page's fullscreen. A program's Esc does not. If the page has not left in 10 seconds, whether you pressed
  Esc, the page was taken off screen by a tab switch, or a refused entry was ended, a panel asks whether to replace the
  page. Replace Page ends the page's process and loads it again in its tab. Keep Waiting leaves it, and your next Esc asks
  again. A page that was closed with its tab gets End Page, which loads nothing. A page that waits for you in its own
  dialog is asked about only if it stays after you answer.
- A page in fullscreen stops answering while another tab whose page shares its process waits in a dialog, and it cannot
  leave until the dialog ends. While the page's fullscreen window is on screen, uniterm dismisses such a dialog at once,
  as a closed card would, so a program sees the same answer. Once that window is gone, as after a tab switch, the dialog
  waits for you, since you can reach its card. A tab whose run ended while its dialog waited is rebuilt instead, as your
  own answer would rebuild it. That ends its process, and the page in fullscreen that shares it ends too. The pane's
  banner and the status bar name the tab, and say when it was rebuilt. The panel never offers to replace a page that
  waits on another tab's dialog, since that would end the other tab's page as well.
- The mark stays until the user presses a mouse button or a key in the page. Esc does not clear it, since Esc gives the
  page no activation. Scrolling does not clear it. A tab whose page was rebuilt starts with no mark.

### Saving Tabs

A program saves a browser pane's tabs through your own Save Tabs As panel. You pick the file and the format, and you
confirm any Replace, so the program never chooses what is written. The commands name the pane, need `pane-control` and
nothing more, and save every tab of the pane, whoever opened it.

| Command        | Needs          | Helper                                | Answers                                     |
| -------------- | -------------- | ------------------------------------- | ------------------------------------------- |
| `save-tabs`    | `pane-control` | `(browser/save-tabs pane)`            | A handle, once the panel shows              |
| `wait-save`    | `pane-control` | `(browser/wait-save pane handle)`     | The outcome, once the save settles          |
| `discard-save` | `pane-control` | `(browser/discard-save pane handle)`  | `{}`                                        |

- `save-tabs` answers with a handle such as `s1` once the panel shows, before you pick. The panel starts in the
  downloads folder, which is looked up first, so the answer can take up to 2 seconds. It spends one `questions` turn,
  and past the budget it is `rate-limited` and shows nothing. A second save while a panel is up in the window, or while
  the pane saves, is refused with `busy`. A window that is not on screen shows no panel, and the call fails.
- `wait-save` answers `{"outcome": "saved", "path": ...}`, `{"outcome": "cancelled"}`, or
  `{"outcome": "failed", "message": ...}` with the message you saw, such as for a write that failed or a file past the
  32 MiB limit. A second wait answers the same.
- `discard-save` frees a handle. A panel still up is dismissed, and nothing is written. A handle that was freed or never
  made is `not-found`.
- The run's end, a revocation, a change of the pane's control, and the pane's close dismiss a panel that is still up,
  and nothing is written. A `save-tabs` still waiting for its folder shows no panel, and fails. A write already running
  finishes, and you hear its outcome as for your own save. Either way a waiting `wait-save` fails as `ended`, which
  never says the save was undone.
- An exec driver's read grant that ends alone leaves its save and its wait standing, since `wait-save` carries nothing
  the grant gave.
- A connection holds at most 32 handles across its panes. A new one drops its oldest settled handle, and one whose
  every handle is still open is refused with `busy`.
- `browser/save-tabs` is the capability for the three commands. An older uniterm refuses each by name as an unknown
  command.

## Browser Direct Methods

These are `send-command` commands to a browser tab that the program opened, and the `uniterm/browser` helpers for them.
Each one names its own capability. `(browser/capabilities)` lists the capability when this build can run it. A command
whose capability is missing is refused with `unsupported`, and the message names the capability.

| Command                | Helper                                               | Capability               | Needs                                |
| ---------------------- | ---------------------------------------------------- | ------------------------ | ------------------------------------ |
| `watch-resource-loads` | `(browser/watch-resource-loads tab &opt on)`         | `browser/resource-loads` | `browser-network-read`               |
| `watch-console`        | `(browser/watch-console tab &opt on)`                | `browser/console`        | `browser-console`                    |
| `watch-network`        | `(browser/watch-network tab &opt on)`                | `browser/network-read`   | `browser-network-read`               |
| `get-response-body`    | `(browser/get-response-body tab request)`            | `browser/network-read`   | `browser-network-read`               |
| `add-interception`     | `(browser/add-interception tab url &named :stage :regex :case-sensitive)` | `browser/network-control` | `browser-network-control` |
| `remove-interception`  | `(browser/remove-interception tab rule)`             | `browser/network-control` | `browser-network-control`            |
| `continue-request`     | `(browser/continue-request tab intercept &named :url :method :post-data :set-headers :remove-headers)` | `browser/network-control` | `browser-network-control` |
| `mock-response`        | `(browser/mock-response tab intercept status &named :status-text :mime :headers :body :base64)` | `browser/network-control` | `browser-network-control` |
| `fail-request`         | `(browser/fail-request tab intercept &named :error)` | `browser/network-control` | `browser-network-control`            |
| `set-cache-disabled`   | `(browser/set-cache-disabled tab &opt disabled)`     | `browser/network-control` | `browser-network-control`            |
| `set-network-throttle` | `(browser/set-network-throttle tab &named :latency-ms ...)` | `browser/network-throttle` | `browser-network-control`    |
| `watch-debugger`       | `(browser/watch-debugger tab &opt on)`               | `browser/debugger`       | `browser-debug`                      |
| `set-breakpoint`       | `(browser/set-breakpoint tab line &named :url :url-regex :column)` | `browser/debugger` | `browser-debug`              |
| `remove-breakpoint`    | `(browser/remove-breakpoint tab breakpoint)`         | `browser/debugger`       | `browser-debug`                      |
| `pause`                | `(browser/pause tab)`                                | `browser/debugger`       | `browser-debug`                      |
| `resume`               | `(browser/resume tab)`                               | `browser/debugger`       | `browser-debug`                      |
| `step`                 | `(browser/step tab kind)`                            | `browser/debugger`       | `browser-debug`                      |
| `set-pause-on-exceptions` | `(browser/set-pause-on-exceptions tab state)`     | `browser/debugger`       | `browser-debug`                      |
| `evaluate-on-frame`    | `(browser/evaluate-on-frame tab frame expression &named :gesture)` | `browser/debugger` | `browser-debug` and `browser-script`, and `browser-input` with `:gesture` |
| `get-matched-styles`   | `(browser/get-matched-styles tab selector)`          | `browser/css-rules`      | `browser-debug`                      |
| `start-profile`        | `(browser/start-profile tab duration-ms)`            | `browser/profiler`       | `browser-debug`                      |
| `stop-profile`         | `(browser/stop-profile tab)`                         | `browser/profiler`       | `browser-debug`                      |
| `take-heap-snapshot`   | `(browser/take-heap-snapshot tab)`                   | `browser/heap-snapshot`  | `browser-debug`                      |
| `watch-raw`            | `(browser/watch-raw tab &opt on)`                    | `browser/raw-inspector`  | `browser-inspector-raw`              |
| `raw-subscribe`        | `(browser/raw-subscribe tab events)`                 | `browser/raw-inspector`  | `browser-inspector-raw`              |
| `send-raw`             | `(browser/send-raw tab method &named :params :worker)` | `browser/raw-inspector` | `browser-inspector-raw`              |
| `next-raw-events`      | `(browser/next-raw-events tab &named :cursor :generation :timeout-ms)` | `browser/raw-inspector` | `browser-inspector-raw` |
| `run-gesture-script`   | `(browser/run-gesture-script tab src &named :world)` | `browser/gesture-script` | `browser-script` and `browser-input` |
| `set-device-scale`     | `(browser/set-device-scale tab scale)`               | `browser/device-scale`   | `browser-emulation`                  |
| `set-timezone`         | `(browser/set-timezone tab zone)`                    | `browser/timezone`       | `browser-emulation`                  |

- `watch-resource-loads` starts the report of the tab's resource loads. Loads are not watched until it runs, so the
  tab's navigation events are never crowded out. Each load that completes is one `resource-loaded` event with `url` and
  `truncated`, `method`, `type`, `status`, `mime`, `cached`, `error`, `main`, and `frame`. The `frame` is the ID that
  `list-frames` gives. It is absent for a load of a document, since that document is not announced yet, and when the
  frame is not on the list. The `type` is one of `document`, `script`, `stylesheet`, `image`, `font`, `media`, `data`,
  and `other`. An event has no header and no body.
  Read the events with `(browser/events)` or `(browser/each-event)`. A caller needs `browser-network-read` to see them.
  The tab's 256-event buffer holds them, so a flood drops the oldest events and counts them in `dropped`. A watched tab
  also shares the run's 512 KiB event budget with the run's other tabs, so one tab's loads can evict another tab's
  events. A page the tab opens is never watched.
- `watch-console` starts the report of the tab's console. It opens a hidden Web Inspector on the tab and turns on its
  developer tools support, so the page's context menu offers Inspect Element until the watch ends. It answers at once
  with `watching`. A `console-watch` event with `state` `ready` follows when the connection is up. Messages from
  before that are not reported. A `console-message` event carries `level`, `source`, `type`, `text`, `truncated`,
  `url`, `line`, `column`, `args`, and `worker`. An `uncaught-exception` event is an error the page did not catch,
  including an unhandled promise rejection, with the same fields and up to 4 `frames`. The `text` is cut to 1024
  bytes, and `bytes` then holds its full size. A report past 16 KiB arrives with `oversized` and no text. At most 8
  `args` come as text of at most 256 bytes each, and an object shows as its description, never as a handle. Messages
  whose source is the network are not reported, since a load's address belongs to `browser-network-read`. A dedicated
  worker that the page starts after the watch began is reported with its `worker` ID. A shared worker, a service
  worker, and a worker that was running before the watch report nothing. A repeat of the previous message is counted
  as lost, not reported. What the page logs past a burst of 256 events, or a steady 200 a second, is counted. A
  `console-watch` event with `state` `lost` carries the `reason`, the `count`, and the `total` since the watch
  started. WebKit itself may deliver fewer lines than a page logs in a tight loop, and no count covers those. The
  tab's 256-event buffer also drops its oldest events and counts them in `dropped`. A `console-watch` event with
  `state` `stopped` and a `reason` ends the watch. The reasons are `user-inspector`, when the user opens Web Inspector
  on the tab, `frontend-gone`, `invalid-message`, when a page logs a value the adapter does not know,
  `revalidation-failed`, `connect-failed`, and `cleanup-failed`. A stopped watch starts again only by another
  `watch-console`. A program watches at most 4 tabs at once and is refused with `busy` past that. The run's end, a
  revoked grant, the tab leaving the controller, and the tab closing end the watch. A page whose log line has a shape
  the adapter does not know can end its own watch, so a script that needs every line should watch for `stopped`.
- `watch-network` starts the report of the tab's network. It shares the tab's hidden Web Inspector with
  `watch-console`, turns on the page's developer tools support, and so offers Inspect Element until the last watch on
  the tab ends. It answers at once with `watching`. A `network-watch` event with `state` `ready` follows. Loads from
  before that are not reported. Each request is a `network-request` event, each response a `network-response` event,
  and each end or failure a `network-finished` event. All carry `request`, an opaque reference to the request that
  `get-response-body` takes. A request event carries `url`, `method`, `type`, `frame`, `headers`, `header-count`,
  `post-bytes`, and, for a redirect hop, `redirect-status` and `redirect-location`. A request body is reported as its
  size only. A response event carries `status`, `status-text`, `mime`, `source`, and `headers`. A finished event
  carries `size`, `size-known`, and `failed`, with `error` and `canceled` for a failure. A load WebKit answers from its
  memory cache is one finished event with `cached` and its `size`. `headers` is a list of `[name value]` pairs cut to
  32 pairs, 64-byte names, 512-byte values, and 4 KiB together, with `header-count` beside and `headers-truncated` when
  anything was cut. They include cookies and authorization. A request a dedicated worker makes arrives as a page
  request. A request of a main document that a cross-site navigation starts is lost before the new page commits, so
  its response and end may arrive with no request. WebSockets are not reported. A `network-watch` event with `state`
  `lost` carries the `reason`, `count`, and `total`, and one with `state` `stopped` and a `reason` ends the watch, for
  the same reasons as the console. A program holds a hidden inspector on at most 4 tabs, for the console or the
  network or both, and is refused with `busy` past that. The tab's 256-event buffer drops its oldest events and counts
  them in `dropped`. A caller needs `browser-network-read` to see these events, and a caller that loses it reads none.
- `get-response-body` reads the body of a finished request by its `request` reference and answers at once with a
  `handle`. Read it with `read-result` in chunks of at most 48 KiB and free it with `discard-result`. A
  `body-finished` event names the `handle`, the `size`, whether it is `text`, and on failure a `reason`. The body is
  decoded, so a gzip response is read as its content. A body may be 2 MiB, and 8 MiB when it is a binary response to
  a `fetch` or an XHR. WebKit returns a script, a stylesheet, a document, or an image as text whatever its declared
  type, so only a fetch or an XHR may take the larger limit. The text limit is lower because WebKit relays a body
  through the app whole, and a body of control characters costs six times its size in the app's memory, which
  measured 185 MB at 8 MiB. A size of zero is never known, and neither is one WebKit reports for a response its cache
  answered, so those are refused with `size-unknown`.
  A body past its limit, a body whose size is not known,
  a response that has not finished, and a reference from another run, another page, another watch, or an evicted
  request are refused with an error that names the reason, and nothing is fetched. A request whose own load a
  cross-site navigation tore has no size to trust, so it is refused with `size-unknown`. A body WebKit no longer holds
  fails the handle with `expired`, and the request is never made again. A tab reads one body at a time, and is
  refused with `busy` while one runs. The run's 32 MiB of results counts a body twice while it is in flight, so a
  body that does not fit is refused with `busy`. The frontend keeps a body for 30 seconds, and the transfer fails
  with `timed-out` when a chunk does not arrive. The size comes from the bytes WebKit received for an unencoded
  response, and from the larger of its own counts for an encoded one, so a size may run over and never under.
- `add-interception` adds a rule and answers at once with its `rule` reference. A rule holds the requests of the tab
  whose whole address is the `url`, or with `regex` whose address matches the expression anywhere. A rule at the
  `request` stage, the default, holds a request before it is sent. A rule at the `response` stage holds it after the
  server answered. A held request is one `network-intercepted` event with `intercept`, `stage`, `rule`, `url`,
  `truncated`, and `method` and `post-bytes` or `status`, `status-text`, and `mime`. It carries no header and no body.
  A rule applies once a `network-control` event with `state` `rule-ready` and its `rule` arrives, so wait for that
  before the page action that should be held. A request sent sooner may pass. After a cross-site navigation swaps the
  page target, requests also pass unheld until a `network-control` event with `state` `reapplied` arrives. A rule
  WebKit or the frontend refuses arrives as `rule-failed` with a `reason` and is gone. A pattern the frontend cannot
  compile is `bad-pattern`. A removal WebKit refuses is `rule-failed` too, and the rule stays until the run ends,
  when a reset removes it again. The bridge matches rules in the frontend's JavaScript. It does not match an address
  over 2048 characters, so that request is not held and continues. A pathological regular expression can still stall
  the frontend's thread, which also runs the answers and the 40-second fallback, so a held request stays held until
  it recovers. WebKit matches regular-expression rules in the page's own process as well. A program holds 32 rules, patterns of 2048 bytes, and 64 held
  requests at once. A request past 64 continues at once and counts in a `lost` event with the reason
  `intercept-overflow`, and a burst past 128 reports with `intercept-rate`. Control opens the same hidden inspector as
  the watches, counts against the same 4 tabs, and offers Inspect Element until it ends. A `network-control` event
  reports `ready`, `rule-ready`, `rule-failed`, `lost`, `expired`, `answer-failed`, `cache-ready`, `cache-failed`, `reapplied`, and
  `stopped` with a `reason`, such as `user-inspector` or `view-replaced`. A caller needs `browser-network-control` to
  see the events and the commands.
- `continue-request`, `mock-response`, and `fail-request` answer a held request by its `intercept` reference and
  return `answered` at once. What WebKit says later arrives as `answer-failed`. `continue-request` with no other
  argument lets the request go. At the request stage `:url`, `:method`, `:post-data`, `:set-headers` as `[name value]`
  pairs, and `:remove-headers` change it, applied on top of its own headers, at most 16 edits. A response cannot be
  edited, only replaced by `mock-response`. A mock sends `status` 100 to 599, `status-text`, `mime`, up to 16
  `headers`, and a `body` of text or `base64`, each at most 16 KiB decoded. `fail-request` takes `general`,
  `access-control`, `cancellation`, or `timeout`, and works at the request stage only. A request nobody answers within
  30 seconds continues unmodified and an `expired` event names it. A late answer, an answer twice, a reference from
  another run or page or control, and one after the view was replaced are refused with `not-found`.
- `set-cache-disabled` turns the page's cache off with true, on with false, and gives it back to the inspector's own
  setting with no argument. The hidden inspector keeps storage of its own, in memory, so the user's Disable Caches
  choice, Local Overrides, and stored breakpoints in Web Inspector never reach a controller's tab, and nothing the
  hidden inspector saves reaches the user's. The cache setting lives only while the hidden inspector is connected, so
  when the last watch or control on a tab ends the page caches as usual. The bridge also keeps breakpoints inactive
  while it runs, except while a controller debugs the tab, so a `debugger` statement in a page does not pause it or
  bring a window up, and a reset gives the frontend's own setting back.
- Everything control holds ends with the run, a revoked grant, the tab leaving the controller, a replaced view, the
  tab closing, or the user opening Web Inspector. Rules go, held requests continue unmodified, and the cache returns.
  No request is replayed.
- `set-network-throttle` is refused with `unsupported`, naming `browser/network-throttle`. This WebKit's inspector
  protocol has no command that slows the network.
- `watch-debugger` starts controller debugging of the tab, or with false stops it and resumes the page. It opens the same
  hidden inspector as the watches, counts against the same 4 tabs, and offers Inspect Element until it ends. A
  `debugger` event with `state` `ready` says breakpoints and pauses work. The frontend consumes every pause, so a
  page's own `debugger` statement never pauses it and never brings a window up. A pause the page caused is resumed at
  once and counted in a `foreign-pauses` event. A tab that has a pop-up, or is one, is refused with `shared-page-group`,
  since a pause measured here stopped a pop-up's timers and a pop-up belongs to no controller. A pop-up that appears
  while the tab is debugged ends debugging the way a recovery does.
- `set-breakpoint` sets a breakpoint at a `line` of a script, by its whole `:url` or by a `:url-regex` its address
  matches, and answers at once with a `breakpoint` reference. A regular expression runs in the page's process, so a
  backtracking one can stall the page. A program holds 32 breakpoints and patterns of 2048 bytes. A `debugger` event
  with `state` `breakpoint-resolved` says WebKit found the line, and `breakpoint-failed` says it did not. A breakpoint
  has no condition and no action, since both would run page code. A pause is one `debugger-paused` event with
  `episode`, `reason`, `breakpoint` when one of the program's own caused it, `frames`, and `frames-cut`. A frame is
  `index`, `function`, `url`, `line`, and `column`, and at most 16 are kept. The frame's `index` names it for
  `evaluate-on-frame` for as long as the page stays in that pause.
- A pause lasts at most 30 seconds from the first pause of an episode. A step keeps the episode and its deadline. A
  resume ends it, and a later pause starts a new one. At the deadline the host resumes the page and removes the
  breakpoints, a `debugger` event with `state` `deadline` and `recovered` says so, and debugging stays off. Every
  debugger command is refused with `not-found` and `recovered` until `watch-debugger` starts it again. So a recurring
  breakpoint cannot pause the page a second time. The pane shows a card over a paused page with Resume and Stop.
  Resume does what the deadline does. Stop ends every inspector feature of the tab, console and network too, with the
  stop reason `user-stopped`. A paused tab in the background shows a marker in the tab bar. The timer and the pane
  never wait on the program, so they work while it reads no event and while an evaluation is unanswered. If the
  frontend cannot confirm a resume, debugging ends with `cleanup-failed`, and the pane says so and offers Reload. The
  tab is never reloaded on its own.
  A step sends no resume. One that leaves the outermost frame pauses at the next statement the page runs, and when the
  page runs none it settles after 2 seconds as a `debugger-resumed` event, which ends the episode. The
  user's own navigation, by address, Reload, Back, or Forward, resumes a paused page first and clears the stopped card.
- `evaluate-on-frame` runs `expression` in a frame of the current pause, signed in as the user, and answers with a
  handle. It runs page code, so it needs `browser-script` as well as `browser-debug`, and a call without it is refused
  as `permission-missing`. The tab counts as scripted, so the run's end rebuilds it and cuts what the code started. The
  result is read with `await-debug-result` after a `debugger` event with `state` `result` names it. It is JSON of a `kind` and a `value`: a string up to 4096 characters, a number, a boolean, `undefined`, or `null`, a
  `string-too-long` with its `size`, an `object` whose `value` names its type, or an `error`. No object of the page's
  ever leaves it. `:gesture true` makes the page see user activation and needs `browser-input` as well. A tab the page
  opens in answer spends an `opening` turn. Without it no activation was measured on this build. An expression that
  never returns leaves the page unable to resume, and the debugger ends with `cleanup-failed`. A call with no answer
  in time fails its handle with the kind `timed-out`, and the page may still run it.
- `get-matched-styles` answers with a handle for the CSS rules that match the first element a selector finds, at most
  32 rules with 24 properties each, with their selector, origin, address, and `!important`. A reply the size of a whole
  page is cut in the frontend, and WebKit has relayed it through the app before the cut.
- `start-profile` profiles the page for at most 5,000 ms and answers with a handle. The frontend keeps a compact copy of
  frames and samples, refuses one past 8 MiB with `too-large`, and sends it in chunks. The relay is not bounded.
  WebKit sends the whole profile through the app before the frontend can measure it, and no option limits a profile's
  depth or samples. On this debug build a busy page of 1.5 seconds gave 22 KB. A page that recurses 8,000 deep gave a
  message of 39 MB for 1.5 seconds, which the frontend refused as `too-large`, with a 130 MB peak in the app and the
  main actor stalled for 67 ms. At the 5 second cap that page delivered nothing in 23 seconds. `stop-profile` ends a
  profile early. A page being recorded in a user's timeline refuses with `busy`.
- `take-heap-snapshot` is refused with `unsupported`, naming `browser/heap-snapshot`. A snapshot has no size parameter,
  so there is no bound to check before WebKit sends it. On this build a snapshot of a small page was 185 KB, and a
  real page is far larger.
- `watch-raw` starts raw protocol access to the tab, or with false ends it. It opens the same hidden inspector as the
  watches, counts against the same 4 tabs, and offers Inspect Element until it ends. A raw record with `state`
  `ready`, read with `next-raw-events`, says calls work. `browser-inspector-raw` reads the DOM, the style sheets, and
  the main origin's storage of tabs the program opened, and the events they raise, which include console messages and
  network events with their headers. A command that runs page code or edits the page needs `browser-script` as well,
  and is refused with `permission-missing` without it. Page code runs as the user and can write that origin's storage
  and cookies, send requests, and navigate, and what it wrote or sent stays after the run. Raw does not pause a page,
  hold or change a request, set a breakpoint, or capture, and it grants nothing that cookies, input, or capture grant.
- `send-raw` sends one protocol command of uniterm's admitted table and answers at once with a handle, since a call may
  change the page. The reply is JSON, read with `await-raw-result`. A record of kind `result` in the raw ring names the
  handle. The table names every command the frontend registers for the page, and a command it does not name is refused
  before anything is sent. A refusal names its class: `frontend-owned` for a domain switch or a target route,
  `typed-route` for what a typed command already owns, `unbounded-bulk`, `shared-scope` for cookies and storage
  writes, `no-reset` for inspector state uniterm cannot take back, `user-visible`, `navigation-or-capture` (which
  includes the canvas and layer image reads), `unmeasured`, `webkit-changed`, and `unknown`. `webkit-changed` means
  the running WebKit no longer has the command, or takes other parameters for it, and the other commands go on. A call
  that creates objects uses the object group `uniterm-raw` whatever it sends, and ending raw releases the group.
  `includeCommandLineAPI` and `saveResult` are refused. `emulateUserGesture` needs `browser-input` as well, and a tab
  the page opens in answer spends an `opening` turn. A `contextId` or object id, including one in the `arguments` of
  `callFunctionOn`, must name a page-world context of the tab's main origin, so uniterm's own content worlds are out of
  reach, and a format the frontend does not know is refused. An object id or style sheet id must be one a raw reply or
  event handed out, or the call is refused as `not-issued`, so ids that the frontend or the typed debugger hold are out
  of reach. A `frameId` must be a frame of the main origin, and `Page.getResourceTree` and `CSS.getAllStyleSheets` leave
  other origins' frames and sheets out of their replies. Storage commands need the main frame's origin, and
  `IndexedDB.requestData` takes at most 100 results a page. `:worker` names a live dedicated worker the bridge tracks,
  for the `Runtime` commands only. `DOM.getDocument` answers from the document the frontend holds, since WebKit's own
  answer would cancel every node id the frontend and the program hold. A call that runs code or changes the page makes
  the tab count as scripted, so it is rebuilt when the run ends. Four calls run at once, and a fifth is refused with
  `busy`.
- A raw reply is checked after WebKit has relayed it whole through the app, so the limits bound what is kept and
  forwarded and not the relay. A reply up to 16 KiB is read inline. A larger one waits in the frontend and the host
  pulls it in chunks, up to 8 MiB. A reply past 8 MiB, or past the frontend's parse limit of 32 Mi characters, is
  refused with `too-large` and its size. A reply that fails the host's check, such as a value nested past 32 levels,
  fails its own call with `invalid-reply`, and the session goes on. A typed body or profile read takes the transfer
  slot from a raw result that waits for it, and that raw call fails as `preempted`. A raw result counts toward the
  run's 32 MiB.
- `raw-subscribe` replaces the raw subscriptions with up to 32 event names. A name may not be a target or worker
  wrapper, an inspector or tracking event, or an interception event, and raw cannot turn a domain on, so only the
  frontend's own domains raise events. `next-raw-events` reads the raw ring, which holds 1,024 records or 1 MiB for the
  tab's session, with at most 16 KiB each and 8 MiB for the run. An event past 16 KiB, one the lane's rate dropped, and
  an evicted one are counted by reason in `dropped` and never stored. Raw events never enter the typed event buffer.
  A read fits the script reply limit and leaves what does not fit behind the cursor. One read waits per tab, and a
  waiting read checks `browser-inspector-raw` and its session again when it completes. Ending raw, the run, a revoked
  grant, a replaced view, the tab closing, or the user's inspector discards the ring.
- `run-gesture-script` runs the source in the main frame as the user's own click would start it, so the page sees user
  activation. The source is the body of a synchronous function. It does not await a promise. Its answer is read with
  `await-result`, as run-script's is. It needs `browser-input` as well as `browser-script`, since it grants what input
  grants. A caller that holds only one of them is refused with `permission-missing`. A tab the page opens in answer
  spends an `opening` turn of the program's budget, and does not open when none is left.
- `set-device-scale` sets the device scale a tab reports, from 0.5 to 4. A scale of 0 clears it. It reaches the one tab.
  A pop-up the page opens keeps the native scale. It survives navigation and a rebuild of the tab's view.
- `set-timezone` is refused in this build. The process-pool route failed its smoke test, since a pop-up inherits its
  opener's zone, and a tab that exists cannot take a pool without being recreated. The per-target protocol route was not
  tried.
- Nothing set by these commands reaches the saved layout. Each ends with the run, a revoked grant, or the tab leaving
  the controller.
- `run-script` gives the page no user activation, so it adds no power that input grants. Where the running WebKit lacks
  the private method for that, uniterm cannot run a script without activation. There `run-script` also needs
  `browser-input`, and a caller without it is refused with `permission-missing` and an error that names browser input.

## Canvas Diagrams

`(import uniterm/canvas)` finds the diagram module, which is built in like `uniterm/browser`. Its helpers send canvas
commands for you, so each needs pane control of the canvas pane. A packaged file named `uniterm/canvas` is never read.

```janet
(import uniterm/canvas)

(def d (canvas/diagram pane))
(def a (canvas/node d "Start" :at [20 20]))
(def b (canvas/node d "End" :at [240 20]))
(def e (canvas/connect d a b :label "go"))
(canvas/move-node d b 240 160)
```

| Helper                                                                   | What it does                                       |
| ------------------------------------------------------------------------ | -------------------------------------------------- |
| `(canvas/diagram pane &named :width :height :background)`                | Starts a diagram and makes it the pane's diagram   |
| `(canvas/node d label &named :at :size :shape :style :font :padding :corner-radius)` | Draws a node and returns its id |
| `(canvas/update-node d id &named ...)`                                   | Changes the named fields of a node                 |
| `(canvas/move-node d id x y)`                                            | Moves a node                                       |
| `(canvas/connect d from to &named :label :font :style :start-marker :end-marker :waypoints)` | Draws a connector and returns its id |
| `(canvas/disconnect d id)`                                               | Removes a connector                                |
| `(canvas/remove-node d id)`                                              | Removes a node and every connector that joins it   |
| `(canvas/batch d f)`                                                     | Runs `f` and sends its calls' changes as one call  |
| `(canvas/graph d nodes edges)`                                           | Draws many nodes and connectors as one call        |
| `(canvas/box d id)`                                                      | Reads a shape's box, as `bounds` answers, outside a batch |
| `(canvas/revision d)`                                                    | The revision of the diagram's last commit          |
| `(canvas/layout d &named :direction :rank-gap :node-gap :margin)`        | Places the nodes in ranks and routes the connectors |

- **One call, one revision.** Each drawing call sends what changed and one `commit`, so the user never sees a call
  half done. `batch` and `graph` make one call of many. A node that moves is sent alone, with an `update`, and the
  canvas reroutes its connectors. A batch that adds a node and removes it sends neither.
- **Nodes.** `:shape` is `:rect`, the default, `:circle`, or `:ellipse`. `:at` is `[x y]`, a rectangle's top-left
  corner or a circle's or ellipse's center, and `[0 0]` unless given. `:size` is `[width height]`. A node with no
  `:size` fits itself to its label. `:style` and `:font` take the canvas's own fields. Nodes draw in a layer named
  `nodes`, above the layer `edges` that connectors draw in.
- **Connectors.** An end is a node the diagram made, or the id of a shape you added by hand. A connector cannot end at
  a connector. `:end-marker` is `:arrow` unless given.
- **Ids.** The module's ids start with `~`: `~n` and a number for a node, and `~e` and a number for a connector. The
  number never repeats while the module is loaded, across diagrams and panes, and a REPL keeps the module from one form
  to the next. An id you pass that starts with `~` must be one this diagram made, or it is refused as `:bad-argument`.
  So an id you write by hand, such as `n1` or `box`, never collides with one the module makes. Do not give a shape you
  add by hand an id that starts with `~`.
- **Redraws.** A diagram's first call redraws the pane whole: a `clear`, the extent, the background when given, the
  layer order, and every shape, in one commit. The clear removes shapes you added by hand. A new `diagram` on the same
  pane starts over this way, so the same drawing evaluated twice under one grant replaces the scene in one revision,
  with no id error. The older diagram then raises `:superseded`. A connector to a shape you added by hand cannot be
  redrawn, since the clear removes the shape, and a redraw refuses it by name until you disconnect it.
- **Failures.** When a call fails, the canvas shows no part of it, and the diagram goes back to how it was before the
  call. The error is raised as it came, such as the canvas's own refusal after the user's Clear Canvas or a revoke. The
  diagram then redraws whole on the next call. A `batch` whose function raises sends nothing. A call that never
  finished, such as one Ctrl-C stopped or one in a fiber that yielded inside a batch and was never resumed, is undone
  the same way at the next call.
- **Reading a box.** `box` reads the scene the last commit made. Inside a `batch` of the same diagram it is refused as
  `:bad-argument`, since the batch's changes are not on the canvas yet. Read the box after the batch. A read the canvas
  refuses for a bad id changes nothing. A refused read that carries the canvas's notice of a user's clear or a revoke,
  or an interrupted read, makes the next call redraw whole. `box` reads one id. The canvas's own `bounds` command
  takes up to 1,024 ids, but a reply to a script carries at most 63 KiB. So a `bounds` sent with
  `uniterm/send-command` for many ids can fail as `:reply-lost`, with "the command ran, but its reply is too large for
  one reply". Read 256 ids at a time, as `layout` does.
- **Bounds.** One command carries at most 32 KiB of arguments. The module packs shapes into as many commands as that
  takes, counting their JSON bytes exactly, and still commits once. A single shape past the bound is refused by name
  before anything is sent. The canvas stages at most 1 MiB before a commit. A call that would stage more fails with
  the canvas's error intact, and a later, smaller call recovers. A redraw stages every shape, so a diagram whose shapes
  pass 1 MiB together cannot be redrawn, and its redraws fail with that error.
- **Layout.** `layout` places the diagram's nodes in ranks, top to bottom with `:direction :tb`, the default, or left
  to right with `:lr`. It reads each node's size from the canvas, so a node that fits its label is placed by its real
  size. It routes each connector between two of the diagram's nodes through waypoints. An edge that skips ranks bends
  in the gaps between them and passes no node. An edge between adjacent ranks stays straight unless that line would
  pass through another node. `:rank-gap` is the space between ranks, 48 unless given. `:node-gap` is the space between
  nodes in a rank, 32 unless given. `:margin` is the space around the drawing, 20 unless given. The gaps must be from
  4 to 10,000, and the margin from 0 to 10,000. Every coordinate it sets is whole. The canvas clips its drawing to the
  extent, so a diagram's `:width` and `:height` are the extent's least size. When the drawing is larger, the layout
  grows the extent to hold it. It never shrinks it.
- **What a layout leaves alone.** A layout places once, with one commit, and returns
  `{:ranks :nodes :bend-points :width :height}`, the last two the drawing's size with its margin. Inside a `batch` of
  the same diagram it returns nil, since it runs when the batch ends, and the batch still commits once. A node drawn later goes where its `:at` puts it, and `move-node` after a layout sends that node alone. A
  connector to a shape you added by hand keeps its own waypoints. A loop to itself gets none, and repeated edges
  between the same two nodes share one route. A cycle is laid out with one of its edges pointing back up.
- **Layout bounds.** Before it sends anything, a layout works out how many bend points its edges could take. When they
  could pass the canvas's 1 MiB staging bound, or make one connector pass a command's 32 KiB, it is refused as
  `:bad-argument` by name, nothing is sent, and the message gives the bend-point count. Lay such a diagram out in
  parts, as smaller diagrams. The bound is reckoned high, so a layout near it may be refused that would have fit. The
  canvas counts staged bytes its own way, so a layout that passes this check can still meet the canvas's own staging
  refusal partway through. That error is raised as it came, and the next call redraws whole, as after any failure.
  A connector takes at most 256 waypoints. A layout that would give one connector more bend points than that is
  refused as `:bad-argument`, naming the connector and its count. A route's bend points are known only once the
  nodes' sizes are read, so that refusal comes after the nodes are staged, before any placement is sent, and the next
  call redraws whole.
- **Layout size.** A canvas coordinate is at most 10,000,000. A layout whose gaps and margin alone would pass that, for
  its count of ranks and its widest rank, is refused by name before anything is sent. One that passes it only once
  the nodes' sizes are known is refused after the nodes are staged, and the next call redraws whole.
