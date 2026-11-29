# Scripting Conventions

A program that scripts uniterm names every place it acts on. It never leans on the user's focus or selection, and
uniterm never fills a target in for it. This page covers how a program names a place, how it finds one, and what an
alias is. The [Janet functions](#the-functions) it calls are in the `uniterm` module.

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

A reply uses the keys `:window-id`, `:pane-id`, and `:tab-id`. The keys `:window`, `:pane`, and `:tab` are retired, and
no reply carries them.

## What a Call Takes

A call names its target. A call with no target, or one that names an old numeric form, is refused.

- A pane-level call takes a pane identity. These are `open-pane`, `open-tab`, and `request-layout`, and an applet
  command that acts on the pane as a whole, such as the browser's `open`.
- A call on an applet with tabs takes a tab identity. This holds for `send-command` and `send`. A pane identity is
  refused for such an applet, and the refusal says to name a tab.
- A call on an applet with one tab takes the pane identity or the tab identity.
- `list-panes` takes a window identity.
- A call that acts on no pane, such as `post-status` and the clipboard calls, names no target.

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
tab it runs in.

A pane result is `{:window-id :pane-id :applet :title :owner :control}`. A pane is listed once, however many tabs it
holds. It is a pane the program may address at pane level: its own pane and the members of the groups it owns, while
they are remote-controlled. A pane result may hold no tab of the program's, so a program can still open a tab there or
lay out from it.

`:order :nearest` is refused by name for a program with no pane of its own, such as an external program. It orders by
`:first` or `:last` instead. A nearest order never picks a place when a later call arrives. The program gets
identities, then names them.

`list-panes` lists every pane of a window the program may address, with each pane's tabs and each tab's owner.

## Layouts

A layout names a pane that is already open by `{:pane-id "..."}`. The keys `:pane` and `:window` are retired in a layout
and refused by name. A reply to `request-layout` is `{:window-id ... :panes [...]}`, with a struct of `:window-id`,
`:pane-id`, and `:tab-id` for each leaf, in order.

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

## The Functions

| Function             | Takes                                 | Answers                                          |
| -------------------- | ------------------------------------- | ------------------------------------------------ |
| `list-windows`       | Nothing                               | The program's own window, with its pane identity |
| `list-panes`         | A window identity                     | The panes it may address                         |
| `find-tabs`          | An optional query                     | Tab results                                      |
| `find-panes`         | An optional query                     | Pane results                                     |
| `open-pane`          | A kind, and a pane identity or `:own-window` | The new pane and its first tab           |
| `open-tab`           | A pane identity                       | The new tab                                      |
| `send`               | A tab or pane identity, a name, content | The pane and tab it filled                     |
| `send-command`       | A tab or pane identity, and the command | The applet's reply                             |
| `request-layout`     | A pane identity, and a layout         | The panes of the layout                          |
| `open-form`          | A form                                | The form's handle, and its pane and tab          |
| `capture`            | A tab or pane identity, and `:of`     | A handle, the PNG's size, and whether it was cut |
| `read-capture`       | A handle, and a byte offset           | A chunk of the PNG, and its offset               |
| `discard-capture`    | A handle                              | Nothing                                          |

## Captures

`capture` takes an image of a tab or a pane as a PNG. It needs the `pane-capture` permission and pane control.

- `:of` is `:tab`, the default, `:pane`, or `:full-page`. A tab or full-page capture names a tab identity, or `:own-tab`.
  A pane capture names a pane identity and no tab. Naming the wrong kind of place is refused by name.
- The call waits until the image is ready, for at most ten seconds. The user sees the pane as pending and may cancel it.
- An image shows only tabs the program opened and the tab it runs in. A pane capture also shows every title in the tab
  bar, so each of them must be the program's own. A refusal for this carries the reason `outside-tab-scope`.
- An image shows a file of the user's only where the program's read scope holds the file. Otherwise the capture is
  refused with `outside-read-scope`. A map the program may not read is captured without the file's pins and the pin
  list's rows. It is still captured at the region the user chose, which after a file load is fitted to the file's pins,
  so the image shows the file's extent.
- A failure raises a struct of `:kind` and `:message`. A failure of the capture itself begins its message with the
  reason, such as `outside-tab-scope:`, which is a published name that programs may switch on.
- `read-capture` returns chunks of at most 48 KiB. A chunk may be shorter, so the next offset is the offset plus the
  length of `:data`. An empty chunk ends the image. A read does not free the handle. A tab holds 16 handles, so
  `discard-capture` the ones already read. A pane close, the program's end, and its revocation free the rest.

