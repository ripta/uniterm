# ADR-01: Terminal Engine Boundary

**Status:** accepted
**Date:** 2026-10-31

## Context

uniterm's terminal applet uses libghostty as its terminal engine. The interface libghostty offers an app that embeds
it is not stable. It calls itself an internal interface, built for Ghostty's own macOS app.

The engine starts the program a terminal runs, and owns the connection to it. The app sends input and receives events.
It never sees the raw bytes.

Much of uniterm reaches the terminal, and later work will reach it too.

## Principles

- **P1**: The terminal engine is reached through one module, and through uniterm's own interface to it. No type from
  the engine appears outside that module. The engine's interface is unstable, so the boundary keeps each upgrade inside
  one module and lets the engine be replaced.
- **P2**: That interface works at the level of a terminal session, never at the level of the bytes a terminal
  exchanges. The engine owns the running program and the connection to it, so a session is the only level an engine
  like it can serve.

## Consequences

- Each new terminal capability needs an addition to the interface before a caller can use it. A caller never reaches
  past the interface for a shortcut.
- The interface is internal, not published. It can change in step with its callers.
- An engine that works at the level of bytes would need its own session layer beneath the interface.

## Alternatives Considered

- **Use the engine directly wherever needed.** Every upgrade of the engine would then ripple through the app, and no
  replacement would be possible.
- **An interface at the level of bytes.** It cannot host an engine that owns the running program.

## Amendments

- 2026-12-24: Rewritten as principles with handles, and retitled from "libghostty Is Reached Only Through the Terminal
  Surface Protocol". The decision is unchanged: one module reaches the engine, through a session-level interface. The
  list of what the interface covers and the note on which milestone checks it are how the rule is carried out. Removed
  the Decision and Rationale sections: "Only one module talks to libghostty: the terminal surface module. No libghostty
  type appears outside it. UTERM-001 M2 holds the checks that enforce this. Everything else talks to the terminal
  through uniterm's own terminal surface protocol. The protocol sits at the terminal-session level. It covers spawn,
  input, resize, terminal actions, appearance updates, focus, the hosted view, and the running-state query. It also
  carries events for title, working directory, prompt marks, notifications, clipboard requests, and exit. It never sits
  at the VT level." and "The boundary limits libghostty's churn to one module. Each upgrade touches that module and
  nothing else. A session-level protocol is the only level libghostty can host, since libghostty owns the pty. It is
  also the level SwiftTerm's process view works at. So SwiftTerm, or Ghostty's first-party Swift package once it ships,
  can replace libghostty in one module."
- 2026-12-24: Context, Consequences, and Alternatives reworded to match. They read: "uniterm's terminal applet uses
  libghostty. Its embedder API, `ghostty.h`, is not stable. It calls itself Ghostty's internal embedder API, built for
  Ghostty's own macOS app. It points external embedders to libghostty-vt instead. libghostty's surface spawns the child
  process and owns the pty. The embedder sends input events and receives actions through callbacks. It never sees raw VT
  bytes. Later work reaches the terminal too. The palette, Janet scripts, control and trust, and shell blocks all do."
  and "- Each new terminal capability needs a protocol addition before a caller can use it. A caller never reaches past
  the protocol for a shortcut. - The protocol is internal, not published. It can change in step with its callers. - A
  VT-level backend, such as libghostty-vt with uniterm's own pty, would need its own session layer beneath the
  protocol." and "- **Use GhosttyKit directly wherever needed.** Every libghostty upgrade would then ripple through the
  app, and no fallback would be possible. - **A VT-level protocol.** It cannot host libghostty's surface, which owns the
  pty."

## References

- UTERM-001: "Terminal surface behind an internal protocol" and "How to get libghostty"
