# A PNG with damaged pixel data shows as a black image with no warning

**Status:** fixed
**Fixed:** 2026-12-04
**Found:** 2026-11-29, during the user's check for UTERM-070 M5
**Estimate:** small to medium; one non-trivial design call, below. Reproduced on the pinned macOS SDK.

## Observed

The user opened a good PNG in the image viewer, then chose, with Open in This Pane, a PNG whose signature and header
are valid and whose image data is garbage. The viewer replaced the good image with a black rectangle of the header's
size, and showed no warning. The same file opened in a new pane showed the same black rectangle.

UTERM-070 says a file that fails its full load keeps the old one and warns. This file never fails, so that path never
runs.

## Cause

`PixelRenderer.render` (`ImageDecoding/PixelRenderer.swift:82-98`) decodes a non-HDR image with
`CGImageSourceCreateThumbnailAtIndex`, and treats any non-nil result as success. For a PNG with a valid `IHDR` and a
damaged `IDAT`, ImageIO returns a thumbnail of the header's size whose pixels are all zero, and
`CGImageSourceGetStatusAtIndex` reports the image as complete. `CGImageSourceCreateImageAtIndex` on the same file
returns nil.

Checked with a small program against the two files: a good 400×300 PNG gives a thumbnail with nonzero pixels; the
damaged one gives a 400×300 thumbnail whose pixel sum is 0, with status complete.

The tests' damaged PNG is the signature followed by junk, with no `IHDR`. ImageIO rejects it outright, so the tests
never reach this case.

## Fix

This needs a design call. Options:

- Decode the full image before showing it, with `CGImageSourceCreateImageAtIndex`, and fail when it returns nil. This
  catches the case ImageIO itself detects. It costs a full decode of every image, which the thumbnail path avoids for
  large images.
- Decode the full image only when the thumbnail comes back all zero. It costs nothing for most images, but a real
  all-black image pays for a second decode.
- Accept it. A damaged image shows black, and the user can see it is wrong.

### Triage notes, 2026-12-04

The code is unchanged since the report. `PixelRenderer.render` still accepts any non-nil thumbnail
(`Packages/UnitermKit/Sources/ImageDecoding/PixelRenderer.swift`, the non-HDR branch).

A second probe used a PNG with a valid `IHDR` and 500 random bytes as `IDAT`. The thumbnail was 400×300 with a pixel
sum of 0, and the status was complete. `CGImageSourceCreateImageAtIndex` did not return nil here. It returned a lazy
image. Drawing that image into a bitmap also gave a pixel sum of 0, and the status stayed complete.

So the first two options above do not catch every damaged file. ImageIO only reports damage in some cases. For other
files the full decode succeeds and draws black. The fix has one more choice. It must also say what counts as damaged
when ImageIO reports nothing.

Decisions that are not trivial:

- Detection. Check that the full decode is nil (catches only what ImageIO reports), or also treat an all-zero draw as
  damage (a real fully transparent or all-black image would then warn), or accept the black image.
- Cost. A full decode of every image, or only when the thumbnail is all zero.
- Wording. The warning text for a file that decodes but has no pixel data.

Existing tests (`PixelRendererTests.swift:335` and the `damagedPNG` fixtures) use truncated or headerless PNGs, which
ImageIO rejects outright. A regression test needs a PNG with a valid `IHDR` and a garbage `IDAT`.

Repro files are the user's check folder, `.build/m5-check/black-not-an-error.png` and `good.png`, made by a script
that writes a valid PNG and replaces its `IDAT` with garbage.

## Decided 2026-12-04

The user chose to fail the load when ImageIO reports damage, and to warn when the image decodes to nothing.

- Scan the thumbnail. Only when every pixel is zero, decode the full image. Other images pay nothing extra.
- A full decode that returns nil fails the load. The old image stays, and the warning is the existing "This PNG image
  is damaged and cannot be shown."
- A full decode whose pixels are all zero still shows, with a warning in the form "This PNG image has no visible
  pixels. The file may be damaged." A real fully transparent image warns too, and it still opens.
- Regression tests need a PNG with a valid `IHDR` and a garbage `IDAT`, one for each outcome.

## Revised 2026-12-04

The decision above assumed damaged pixel data decodes to all zero. That holds only for a PNG with alpha. The user's
repro file is RGB with no alpha, and it decodes to opaque black, so an all-zero scan lets it through with no warning.
Asked again with that fact, the user chose to check the PNG's own data:

- Only when the thumbnail is a single black or transparent color, inflate the PNG's compressed pixel data. Other
  images pay only the scan.
- When the data is damaged, the load fails like other damaged files. The old image stays, and the warning is "This
  PNG image is damaged and cannot be shown."
- A real black or transparent image opens with no warning. The "no visible pixels" notice is dropped.
- Other formats keep only ImageIO's own failures.

## Fix

"Fail a PNG load whose pixel data is damaged". When the drawn image is a single black or transparent color, the renderer inflates the PNG's IDAT stream and checks its length against the header. A damaged stream fails the load as "This PNG image is damaged and cannot be shown.", so the old image stays. A real black or transparent PNG opens with no warning. `PixelRendererTests` covers damaged RGB and RGBA data, a valid stream of the wrong length, and real black, clear, and Adam7 images. `ImageViewerAppletTests` checks that a damaged RGB file keeps the old image and warns. The damaged-data tests failed before the check. The user's own `black-not-an-error.png` now fails as damaged.

Not covered: a damaged PNG whose drawn image has any visible pixel never reaches the check. Other formats rely on ImageIO's own failures.
