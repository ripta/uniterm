import AppletKit
import SourceTestSupport
import WindowKit

/// Finds the images of a slide on this Mac's disk as the app does, over a helper that runs in the test
/// process.
public let diskImageFolderLookup: ImageFolderLookup = { read in
  await withInProcessLookups { pool in
    await WindowScripting.imageFolderLookup(over: pool)(read)
  }
}
