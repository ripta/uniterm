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

## Browser PDF, Find, and Page Settings

These are `send-command` commands to a browser tab that the program opened, and the `uniterm/browser` module's helpers
for them. The module's other helpers are described in their docstrings.

| Command             | Needs                              | Helper                               | Answers                                 |
| ------------------- | ---------------------------------- | ------------------------------------ | --------------------------------------- |
| `pdf`               | Pane control, `pane-capture`       | `(browser/pdf tab)`                  | A handle                                |
| `find`              | Pane control, `pane-capture`       | `(browser/find-text tab text ...)`   | A handle                                |
| `set-page-settings` | Pane control, `browser-navigation` | `(browser/page-settings tab ...)`    | The settings now in force               |

- `pdf` writes the whole page as one PDF page. `find` looks for text and answers whether a match was found. Each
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
- A page that waits on a dialog of its own refuses both calls with `failed`, since WebKit answers only after the
  dialog is answered. A page process that ends fails a handle still waiting on it.
- `find` selects the match in the page and scrolls it into view, so it changes what the tab shows. A tab that is not
  selected is searched too. Repeated finds reveal any text the page holds, which the permission's sheet says.
- `set-page-settings` names at least one of `user-agent` (printable ASCII, up to 512 bytes, empty to restore the
  browser's own), `zoom` (0.25 to 5), and `print-media` (true to match print media queries). The settings apply to
  loads that start after the reply. They are never saved in the layout, and the run's end or a revocation restores the
  browser's own, before any rebuild of the tab.

## Browser Cookies

These are `send-command` commands to a browser tab that the program opened, and the `uniterm/browser` helpers for them.
Each needs `browser-cookies`.

| Command       | Helper                                                       | Answers  |
| ------------- | ------------------------------------------------------------ | -------- |
| `get-cookies` | `(browser/get-cookies tab origin)`                           | A handle |
| `set-cookie`  | `(browser/set-cookie tab origin name value ...)`             | A handle |

- The `origin` is an http or https address that a tab the program opened has loaded, by scheme, host, and port. Any other
  origin is refused with `not-owned`, and nothing is read or written. An origin only another program's tab or the user's
  tab has loaded is refused too.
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

## Browser Input

These are `send-command` commands to a browser tab that the program opened, and the `uniterm/browser` helpers for them.
Each needs `browser-input`. The page sees real input, as if the user made it. Pop-ups, clipboard writes, fullscreen, and
sound, which pages allow only after a user's act, are open to it.

| Command     | Helper                                                 | Answers          |
| ----------- | ------------------------------------------------------ | ---------------- |
| `click`     | `(browser/click tab x y &named :count)`                | `{:events n}`    |
| `scroll`    | `(browser/scroll tab x y &named :delta-x :delta-y)`    | `{:events n}`    |
| `press-key` | `(browser/press-key tab key &named :modifiers)`        | `{:events n}`    |
| `type-text` | `(browser/type-text tab text)`                         | `{:events n}`    |

- Each call acts at once and answers with how many events it sent. Nothing waits and no handle is made.
- The tab must be the selected one. Another tab has no view on screen, so its call is refused with `failed`. Input never
  selects a tab. Use `select` first. A tab another program opened is refused with `not-owned`.
- `click` and `scroll` take a point in points from the top-left corner of the page, and the point must lie inside it.
  A point outside is refused with `bad-argument`. A `count` of 2 or 3 is a double or triple click. A positive `delta-y`
  scrolls down and a positive `delta-x` scrolls right, by up to 10000 points on each axis.
  WebKit drops a wheel that arrives before the page's first frame has been committed, and it gives no sign. The reply
  says the events were sent either way, so a script that scrolls right after a load may see nothing move. A page that
  has run a rendering update or two is past it.
- A click moves keyboard focus to the tab, as the user's click does. A key press to a tab that does not hold the keyboard
  takes it first. When the focus move fails, the call answers with `failed` and sends nothing.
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
