import AppletKit
import LookupPool
import SourceAccess

/// Finds the images of a run's input folder through the lookup helpers, under the rule of a read
/// scope that is that folder and no other. The file's contents are read here.
enum HelperImageFolderLookup {
  static func over(_ pool: LookupPool) -> ImageFolderLookup {
    { request in
      let names = ScopedOpen.names(of: request.name)

      guard !names.isEmpty, !request.name.hasPrefix("/"),
        !request.relative.contains(where: { $0.isEmpty || $0 == ".." || $0.contains("/") }),
        let scope = try? ReadScope(approved: [request.folder])
      else { return nil }

      let folder = request.folder == "/" ? "" : request.folder
      let path = folder + "/" + (request.relative + names).joined(separator: "/")

      var waiting = ScopedLookupOpen.Waiting()
      waiting.asker = .pane
      waiting.approval = request.comparison

      return try? await ScopedLookupOpen.open(
        path: path, in: scope, over: pool, protected: request.protected, waiting: waiting
      ).get()
    }
  }
}
