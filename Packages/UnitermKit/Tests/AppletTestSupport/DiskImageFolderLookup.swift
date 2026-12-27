import AppletKit
import SourceAccess

/// Finds the images of a slide on this Mac's disk, in the test process, under the walk a read scope
/// takes.
public let diskImageFolderLookup: ImageFolderLookup = { request in
  try? ScopedOpen.open(
    relative: request.relative, name: request.name, underCanonical: request.folder,
    comparison: request.comparison, protected: request.protected
  ).get()
}
