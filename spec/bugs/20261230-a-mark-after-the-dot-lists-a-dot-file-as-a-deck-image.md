# A folder deck lists a dot file whose name has a combining mark after the dot

**Status:** open
**Purpose:** a folder deck skips names that start with a dot, such as AppleDouble files, per `docs/scripting.md` lines
947 to 949 and the doc comment on `InputFile.isImageName`.
**Reach:** a user who runs a declared script on a folder that holds a hidden image named `.`, then a combining mark or a
zero-width joiner, such as `.<U+0301>x.png`. Only a person or a program that names a file that way makes one. An
AppleDouble file starts with `._`, so it is still skipped.

## Observed

The script's `input-images` returns the hidden file's name with the other images.

The same test misses the other way for a name that ends in U+0600 before its extension, such as `x<U+0600>.png`. The
deck leaves that image out.

## Cause

`InputFile.isImageName` in `Packages/UnitermKit/Sources/ScriptRuntime/ScriptInputFile.swift`, at line 391, tests the
name by characters. `name.hasPrefix(".")` is false when a mark joins the dot. `name.lastIndex(of: ".")` is nil when
U+0600 joins it.

## Repro

A Swift probe on the host, on 2026-12-30:

- `".\u{301}x.png".hasPrefix(".")`: expected true, actual false. The same for U+200D and U+FE0F.
- `"x\u{600}.png".lastIndex(of: ".")`: expected an index, actual nil.

The listing itself is traced and not run. `listImages` in the same file asks `isImageName` of each entry, at line 496,
and lists what passes.

## Fix

Test the first byte for the dot, and find the extension's dot by its byte.

Design call: whether only this function changes, or every test of a file name that compares characters. `isPDFName`
beside it is one. `"x\u{600}.pdf".lowercased().hasSuffix(".pdf")` is false, so such a PDF is read as a text input.
