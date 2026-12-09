# Browser Content Blocking

The browser can block requests with WebKit content rule lists. A list is a JSON file in WebKit's content
blocker format. This page covers the lists, the per-tab switch, and when a change takes effect.

## The list manager

Open Window > Content Blocking Lists. The window shows each imported list with its name, rule count, size, and
status. Import adds a list from a file. Remove deletes the selected list.

- A list is imported as it is. uniterm checks that it is JSON and that each rule has a trigger and an action.
  WebKit then compiles it. A list that fails either step shows a reason and changes nothing.
- A list can hold up to 8 MiB and 150,000 rules. The manager holds up to 16 lists and 32 MiB in total.
- The lists belong to the browser, not to a pane. A list imported in one pane applies to every pane on its next
  load. Clearing website data leaves the lists in place.
- The imported file is kept, so a list can be compiled again. A compiled list is reused after a relaunch.

## The per-tab switch

Each tab has a shield button in its toolbar. It shows whether blocking is on for that tab. The Browser menu has
the same switch as Toggle Content Blocking in This Tab.

- The switch lasts as long as the tab. A new tab and a pop-up start with blocking on.
- Switching does not touch the page on screen. Reload the page, or go to another address, to apply the choice.
- Other tabs keep their own choice.

## What a list cannot stop

Lists take effect when a page's main response is allowed. The request for the page's own address is already sent
by then. A rule that matches the address of the page you open does not stop that page from loading. It stops what
the page then asks for, such as images and scripts, and every later request. Turning blocking off for a tab
changes only the next load, never the page on screen.

## The first load

The first load in a tab waits for the lists to be ready, for up to 10 seconds. If a list could not be prepared,
the tab says so and does not load the page. Loading again tries the list again, and a catalog file that could not
be read is read again. Turn blocking off for the tab to load without it. A link to another place in the page
you are on does not wait for the lists.

## A catalog from a newer uniterm

A catalog file written by a newer uniterm is not changed. The manager says so and refuses imports and removals
until it runs on that version.
