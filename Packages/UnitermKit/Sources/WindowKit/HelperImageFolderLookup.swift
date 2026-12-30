import AppletKit
import LookupPool
import PathNames
import SourceAccess

/// Finds the images of a run's input folder through the lookup helpers, under the rule of a read
/// scope that is that folder and no other. The file's contents are read here.
enum HelperImageFolderLookup {
  static func over(_ pool: LookupPool) -> ImageFolderLookup {
    { request in try? await open(request, over: pool).get() }
  }

  /// The lookup with its refusal kept, which the applet is never told.
  static func open(
    _ request: ImageFolderRead, over pool: LookupPool
  ) async -> Result<OpenedPath, ScopedOpenError> {
    let names = ScopedOpen.names(of: request.name)

    guard !names.isEmpty, !PathNames.isAbsolute(request.name),
      !request.relative.contains(where: { $0.isEmpty || $0 == ".." || PathNames.holdsSlash($0) }),
      let approved = try? ReadScope(approved: [request.folder])
    else { return .failure(.unavailable) }

    let folder = request.folder == "/" ? "" : request.folder
    let path =
      if let base = request.base {
        (base == "/" ? "" : base) + "/" + names.joined(separator: "/")
      } else {
        folder + "/" + (request.relative + names).joined(separator: "/")
      }

    let scope = approved.following(request.hold.map { [request.folder: $0] } ?? [:])

    var waiting = ScopedLookupOpen.Waiting()
    waiting.asker = .pane
    waiting.comparison = request.comparison
    waiting.unheld = request.hold == nil

    return await ScopedLookupOpen.open(
      path: path, in: scope, over: pool, protected: request.protected, waiting: waiting)
  }
}
