# A second running instance brings back the HTTPS-only hosts another instance cleared

**Status:** open
**Validation:** not confirmed by a run; traced through the code, and the repro needs two running instances

## Observed

The user runs two instances of uniterm. In one, Clear Website Data reports "Cleared." The other instance later loads
an HTTPS page that sends a `Strict-Transport-Security` header. The file `Browser/hsts.json` then holds every host the
second instance knew before the clear. The first instance's own new hosts are gone from it too.

## Cause

`HSTSStore` reads the file once, in `init`. `persist()` in `Sources/BrowserModel/HSTSStore.swift` encodes the whole
list in memory and writes it over the file. It never reads the file again and takes no lock. The layout store keeps a
second instance from writing. The HSTS store has no such guard.

## Repro

1. Start two instances that share one Application Support folder. Visit an HTTPS host with an HSTS header in each.
2. In the first, choose Clear Website Data.
3. In the second, load another HTTPS host that sends the header.

Expected: `hsts.json` holds only the host from step 3. Actual, by the trace: it holds every host the second instance
recorded before the clear.

## Fix

A save reads the file again first, under a lock, and applies only its own changes. UTERM-072's "A save reads the file
again first" plans this, and its M1 checks cover it. That proposal is not accepted yet. If it is retracted, this fix
needs its own home. The lock must not make the main thread wait on another instance, per ADR-08.
