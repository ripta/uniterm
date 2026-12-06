# A slide's alt-text box keeps the type size it was first measured at

**Status:** fixed 2026-12-05
**Fixed:** 2026-12-05
**Observed:** 2026-12-05, while tracing `SlideImageTests.testEveryImageThatCannotBeShownLooksLikeAMissingOne`
**Validation:** confirmed by a probe on macOS 26.7.3. The probe was a temporary package test and is not committed.

## Observed

A slide shows an image that cannot be shown as its alt text. WebKit sizes that alt-text box once, from the type size
at that moment. The box never follows a later change of type size. The slide's fit changes the type size after the
box is measured, so the box and the text around it disagree.

The probe showed a slide with two unshowable images, then set `--um-slide-size` on the root by hand:

| Step | First image | Second image | A new `img` with no source |
| --- | --- | --- | --- |
| Settled, type 46.8 px | 64 by 59 | 64 by 59 | |
| Type set to 20 px | 64 by 59 | 64 by 59 | |
| Type set to 60 px | 64 by 59 | 64 by 59 | |
| Type set to 34.56 px, and 50 ms later | 64 by 59 | 64 by 59 | 49 by 44 |
| `alt` set again, and changed and changed back | 64 by 59 | | |
| Second image hidden, laid out, and shown | 64 by 59 | 49 by 44 | 49 by 44 |
| Type set to 20 px again | 64 by 59 | 49 by 44 | 49 by 44 |

So a box is measured when its renderer is built or its load fails. Only building the renderer again measures it
again. Setting `alt` does not.

## What it breaks

- A pane that changes size refits the slide's type. Each alt-text box keeps its old size, so the box is too large or
  too small for the slide.
- The fit tries several type sizes and reads the page's height at each. The boxes do not shrink with the type, so the
  fit judges overflow against stale boxes.
- Each image's failure schedules a fit. When the images fail in more than one turn, a fit runs between them, and the
  later boxes are measured at another type size. Unshowable images then differ in size by when they failed. The slide
  promises that nothing about the page tells a refused path, a missing file, and a file that does not decode apart.
  This is what failed the test in CI three times: boxes of 51 to 55 points wide on one slide.

## Options

- Measure every alt-text box again at each type size the fit tries. `fitSlide` hides the slide's images that have no
  source, lays the page out, and shows them again, each time it sets a size. The fit and the final boxes then both
  follow the type. It costs one more layout for each size tried, which is about nine in a fit that searches.
- Measure the boxes again once, after the fit picks its size. This is less work in the fit. The fit still judges
  overflow against stale boxes, so a slide near its limit can pick a size that then overflows or leaves room.
- Change only the test, so that it measures after every image failed in one turn. The pane-resize and fit problems
  above stay, and so does the difference between images that fail at different moments.

## Fix note

The user chose the first option on 2026-12-05. "Measure a slide's alt-text boxes again at each type size the fit
tries" hides the slide's images that show as alt text, lays the page out, and shows them again, each time the fit
sets a size. An image counts when it has no `src` and chose no source from a `picture`. The fit handles at most 200
of them, like its other checks.

`SlideImageTests.testAnAltTextBoxFollowsTheTypeThroughARefit` pins it. It shows an image with no source and one
whose read is held, shrinks the pane, and then lets the held image fail. Before the fix the boxes were 56 by 51 and
35 by 32 at one type size. All 258 `TextViewerAppletTests` passed after it. `PresentationUITests`, the UI class
that shows slides in the app, passed 3 of 3. No UI test reads an alt-text box.
