import Foundation

/// Reads a file from this module's SwiftPM resource bundle. A missing bundle, a missing file, and
/// an oversized file are each a failure, never a trap, so a broken package turns private
/// capabilities off and leaves the app running.
enum BundledResource {
  static let bundleName = "UnitermKit_BrowserInspector.bundle"

  enum Failure: Error, Equatable {
    case missing
    case tooLarge(Int)
    case unreadable
  }

  /// Where to look for the bundle. A running app reads only its own resources folder. A planted
  /// bundle beside the app, in the folder that holds it, is never read, even when the real one is
  /// missing. A test host has no resources folder of its own. SwiftPM puts the bundle beside the
  /// test executable, so the host also looks in the folders that hold it.
  static func searchDirectories(
    mainBundleURL: URL, mainResourceURL: URL?, anchorBundleURL: URL, anchorResourceURL: URL?
  ) -> [URL] {
    let isApp = mainBundleURL.pathExtension == "app"
    var parents: [URL?] = [mainResourceURL]

    if !isApp {
      parents += [
        mainBundleURL, anchorResourceURL, anchorBundleURL.deletingLastPathComponent(),
        mainBundleURL.deletingLastPathComponent(),
      ]
    }

    return parents.compactMap { $0?.appendingPathComponent(bundleName, isDirectory: true) }
  }

  static func searchDirectories() -> [URL] {
    let anchor = Bundle(for: BundleAnchor.self)

    return searchDirectories(
      mainBundleURL: Bundle.main.bundleURL, mainResourceURL: Bundle.main.resourceURL,
      anchorBundleURL: anchor.bundleURL, anchorResourceURL: anchor.resourceURL)
  }

  /// The first directory that holds `name` answers. A file past `maxBytes` is refused unread.
  static func read(
    _ name: String, maxBytes: Int, searching directories: [URL] = searchDirectories()
  ) -> Result<Data, Failure> {
    for directory in directories {
      let file = directory.appendingPathComponent(name)

      guard FileManager.default.fileExists(atPath: file.path) else { continue }

      guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
        let size = attributes[.size] as? Int
      else { return .failure(.unreadable) }

      guard size <= maxBytes else { return .failure(.tooLarge(size)) }

      guard let data = try? Data(contentsOf: file) else { return .failure(.unreadable) }

      return .success(data)
    }

    return .failure(.missing)
  }

  private final class BundleAnchor {}
}
