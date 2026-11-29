# An exec driver cannot make its first layout, since nothing tells it its pane's number

**Status:** fixed 2026-11-28
**Fixed:** 2026-11-28
**Estimate:** small once UTERM-064 lands; the design call is settled there.

## Observed

Found by a design critique of UTERM-064 on 2026-11-27. A driver's first layout request must place the driver's own
pane, by its number, as `{"pane": N}`. Nothing the driver receives names that number, so a driver cannot write a valid
first layout unless the user puts the pane's number in its arguments by hand.

## Cause

- A first layout must place the pane it starts from, and refuses anything else: "a first layout places the pane it
  starts from once, and no other open pane" (`Packages/UnitermKit/Sources/PaneModel/PaneTree.swift:526-529`).
- The app's hello to the driver carries only the protocol version, the applet type, and the schema version
  (`Packages/UnitermKit/Sources/ExecDriver/ExecDriverChannel.swift:160-165`, `ExecProtocol.swift:112`).
- The driver's environment and argv name no pane (`ExecEnvironment.swift`), and the exec wire has no pane listing.
- The tests write the pane's raw value straight into the frame (`Tests/.../ExecLayoutTests.swift:50`, `398`), which a
  real driver cannot do.

## Repro

1. Declare an exec driver on an image viewer pane whose first message is a `layout` request.
2. Expected: the driver can name its own pane in the layout. Actual, as traced: it has no way to learn the pane's
   number, so its layout is refused.

## Fix

UTERM-064's settled decision: the exec hello carries the identity of the driver's pane, and the driver's `layout` and
`command` frames name their pane by it.

Fixed by UTERM-064 M1, in the commit that moves the driver and fixtures to pane identities. The app's hello carries a
`pane-id`, and a driver names its own pane by it in every `command` and in the body of a first `layout`. The exec tests
no longer write a pane's raw value into a frame. `driver.pl` reads the hello's `pane-id` and places `"@own"` leaves
with it, which a real driver can do.
