# A download to an ExFAT drive cannot finish

**Status:** open
**Observed:** 2026-12-24
**Validation:** not confirmed. The error code was seen on an ExFAT disk image. The download was traced through the code,
not run.

## Observed

A browser download is written under a temporary name and then renamed. On an ExFAT volume, the rename fails, so the
download should end in an error.

## Cause

`finish` in `Packages/UnitermKit/Sources/BrowserApplet/DownloadFiles.swift` renames with `RENAME_EXCL`, which never
replaces a file. ExFAT does not support it and returns `ENOTSUP`. The code treats every error but `EEXIST` as a failure.

## Repro

Not run. Make an ExFAT disk image, choose it as the download folder, and download a file. Expected: the file arrives
under its name.

## Fix

It needs a design call.

1. Claim the name with an empty file that is created only while nothing is there, then rename over it. `FileReplacement`
   does this for saves. A crash between the two steps leaves an empty file, and what another program writes over the
   claim in that moment is lost.
2. Refuse the download before it starts, with a message that names the drive. UTERM-087 refuses new names on such
   volumes in the File Explorer.
