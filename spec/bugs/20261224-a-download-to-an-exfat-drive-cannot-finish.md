# A download to an ExFAT drive cannot finish

**Status:** fixed 2026-12-30
**Fixed:** 2026-12-30
**Observed:** 2026-12-24
**Estimate:** small; one open design decision: how a finished download takes its name on a volume with no exclusive
rename. A name with a random part needs no claim and leaves nothing after a crash, and the name differs from the usual
one. A claim keeps the usual name, and a crash can leave an empty file under it, against the comment in
`DownloadFiles.swift` that a crash never leaves a file that looks finished.

## Observed

A browser download is written under a temporary name and then renamed. On an ExFAT volume, the rename fails. uniterm
warns "Could not download report.txt. The file could not be moved into place. Operation not supported." and removes the
downloaded file, after all its bytes arrived.

## Cause

`finish` in `Packages/UnitermKit/Sources/BrowserApplet/DownloadFiles.swift` renames with `renamex_np` and
`RENAME_EXCL` (line 156). ExFAT does not support it and returns `ENOTSUP` for a free name. A taken name still returns
`EEXIST`. The code treats every error but `EEXIST` as a failure. `BrowserDownloads.finalized` then discards the
temporary file (`BrowserDownloads.swift:396`).

## Who hits it

The download folder is always the user's Downloads folder (`BrowserServices.swift:216`). No setting changes it. So it
takes a `~/Downloads` that is a link to, or a mount of, a volume with no exclusive rename. An external ExFAT drive is
one. UTERM-087's probe read that a Mac's SMB share has none either. No download to a share was run. This is rare.

## Is it a bug?

Yes. UTERM-005 says a download lands in Downloads under a unique name (line 936) and takes its final name when complete
(line 257). Here the download arrives whole and is then deleted. The warning does not say what to do.

The case for intended behavior: UTERM-087 records the user's decision that the File Explorer takes no new names on such
a volume. That decision covers the explorer, not downloads. A refusal there also comes before anything changes, with a
reason. This one comes after the transfer and removes the result. Refusing downloads could still be a fair choice, so it
is one of the options below.

## Repro

Run on 2026-12-29 in the test VM with a temporary package test, since removed. `~/Downloads` was stood in for by a
link to a folder on an ExFAT disk image, injected as the downloads folder. A real web view downloaded a file from the
fixture server. It failed with the warning above and left the folder empty. The same test on a FAT32 image saved the
file.

The same run on ExFAT: a hard link fails with "Operation not supported". Creating a file with `O_EXCL` works, and so
does a plain rename over it.

## Fix

It needs a design call.

1. Claim the name with an empty file that is created only while nothing is there, then rename over it.
   `FileReplacement` does this for saves (`AtomicFile/FileReplacement.swift`, `move`). Names stay as they are today.
   A crash between the two steps leaves an empty file under the final name, which `DownloadFiles` says never happens.
   What another program writes over the claim in that moment is lost.
2. Refuse the download before it starts, with a message that names the drive. This matches the explorer. Downloads then
   never work there. The volume's capability bit also reads clear on FAT32, where the call works, so the check must not
   refuse FAT32 by accident.
3. On such a volume only, rename to a name with a random part, such as `report 4F9A2C.txt`, with a plain rename.
   Nothing can realistically hold that name, so there is no claim and no leftover. The name differs from the usual one.

A separate point for any option: whether a failed final step should keep the finished bytes instead of removing them.

## Fix on 2026-12-30

Option 3, as the user chose: on a volume that refuses the exclusive rename, the file takes its name with a random
part.

Two tests on a real ExFAT disk image in the VM failed first, each with "The file could not be moved into place.
Operation not supported."

- `BrowserApplet/DownloadFiles.swift`: `finish` takes the rename as a parameter. When it answers `ENOTSUP`,
  `EOPNOTSUPP`, `EINVAL`, or `ENOSYS`, `finishUnclaimed` gives the file the name with six random hex digits before
  the extension, with a plain rename. A name seen to exist is passed over, for up to 8 tries.
- `BrowserModel/DownloadName.swift`: `tagged` puts the tag before the extension.
- `BrowserAppletTests/DownloadFilesVolumeTests.swift`, new: on an ExFAT image, a finished file is kept with its bytes
  and its mark, and two downloads of one name both stay. A host that cannot attach an image skips them, as the other
  volume tests do.
- `BrowserAppletTests/DownloadFilesTests.swift`: a rename that answers as ExFAT does gives the random part, on any
  host, and leaves a file of the plain name alone.
- `BrowserModelTests/DownloadNameTests.swift`: the tag's place in a name.

A download to such a volume now lands as, for example, `report 4F9A2C.txt`. Everywhere else, names are as before.

Not changed: a last step that fails for another reason still removes the finished bytes. A download through a real
web view to such a volume was not run again today. `BrowserDownloadTests` passes on the usual volume.
