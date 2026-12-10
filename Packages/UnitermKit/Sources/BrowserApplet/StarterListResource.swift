import BrowserModel
import Foundation

/// Reads the starter list from this module's SwiftPM resource bundle. A missing bundle, a missing
/// file, a file past its bound, and a sidecar that does not say what it should are each a failure,
/// never a trap. The catalog shows the failure as a row that did not prepare, and the first
/// protected load fails with a message, so a broken package never loads pages unprotected in
/// silence.
enum StarterListResource {
  static let bundleName = "UnitermKit_BrowserApplet.bundle"
  static let assetName = "starter-list.json"
  static let metaName = "starter-list-meta.json"

  enum Failure: Error, Equatable {
    case missing
    case tooLarge(Int)
    case unreadable
    case malformed(String)
  }

  /// What the sidecar says about the asset. A relaunch finds the compiled list from the hash
  /// without reading the asset.
  struct Meta: Equatable, Sendable {
    let sha256: String
    let bytes: Int
    let rules: Int
    let snapshot: String
    let converter: Int

    private static let keys: Set<String> = ["bytes", "converter", "rules", "sha256", "snapshot"]

    static func parse(_ data: Data) -> Result<Meta, Failure> {
      guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { return .failure(.malformed("the sidecar is not a JSON object")) }

      guard Set(object.keys) == keys else {
        return .failure(.malformed("the sidecar has the wrong keys"))
      }

      guard let sha256 = object["sha256"] as? String, sha256.count == 64,
        sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase })
      else { return .failure(.malformed("the sidecar has no valid hash")) }

      guard let bytes = object["bytes"] as? Int,
        (1...ContentBlockingBounds.maxListBytes).contains(bytes)
      else { return .failure(.malformed("the sidecar has no valid size")) }

      guard let rules = object["rules"] as? Int,
        (1...ContentBlockingBounds.maxRules).contains(rules)
      else { return .failure(.malformed("the sidecar has no valid rule count")) }

      guard let snapshot = object["snapshot"] as? String, !snapshot.isEmpty,
        let converter = object["converter"] as? Int, converter >= 1
      else { return .failure(.malformed("the sidecar names no snapshot or converter")) }

      return .success(
        Meta(
          sha256: sha256, bytes: bytes, rules: rules, snapshot: snapshot, converter: converter))
    }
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

  static func readMeta(
    searching directories: [URL] = searchDirectories()
  ) -> Result<Meta, Failure> {
    read(metaName, maxBytes: 4096, searching: directories).flatMap(Meta.parse)
  }

  static func readAsset(
    searching directories: [URL] = searchDirectories()
  ) -> Result<Data, Failure> {
    read(assetName, maxBytes: ContentBlockingBounds.maxListBytes, searching: directories)
  }

  /// The first directory that holds `name` answers. A file past `maxBytes` is refused unread.
  static func read(
    _ name: String, maxBytes: Int, searching directories: [URL]
  ) -> Result<Data, Failure> {
    for directory in directories {
      guard let file = locate(name, in: directory) else { continue }

      guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
        let size = attributes[.size] as? Int
      else { return .failure(.unreadable) }

      guard size <= maxBytes else { return .failure(.tooLarge(size)) }

      guard let data = try? Data(contentsOf: file) else { return .failure(.unreadable) }

      return .success(data)
    }

    return .failure(.missing)
  }

  /// The file in a bundle. A package's bundle is flat in a test host and has its files under
  /// `Contents/Resources` in an app that Xcode built, so both places are looked in.
  private static func locate(_ name: String, in directory: URL) -> URL? {
    for folder in [directory, directory.appendingPathComponent("Contents/Resources")] {
      let file = folder.appendingPathComponent(name)

      if FileManager.default.fileExists(atPath: file.path) { return file }
    }

    return nil
  }

  private final class BundleAnchor {}
}

/// The starter list as a built-in source of the catalog.
enum StarterList {
  /// The list's identity in the catalog and in WebKit's store. It never changes, so a changed list
  /// replaces the compiled copy of the one before it.
  static let id = UUID(uuidString: "5a17ed00-5e7a-4e11-9b1d-0c0de11571e5")!

  static let name = "Starter list (EasyList)"

  /// A hash that no list has, for the record of a list the app cannot find.
  private static let missingHash = String(repeating: "0", count: 64)

  /// The built-in list for a running app. A sidecar that cannot be read still gives a list, one
  /// that fails to prepare with the reason, so the browser reports a broken package and never
  /// loads pages unprotected in silence.
  static func builtIn(
    searching directories: [URL] = StarterListResource.searchDirectories()
  ) -> ContentBlockingCatalog.BuiltIn {
    let meta = StarterListResource.readMeta(searching: directories)

    let source: ContentBlockingSource

    switch meta {
    case .success(let found):
      source = ContentBlockingSource(
        id: id, name: name, hash: found.sha256, byteCount: found.bytes, ruleCount: found.rules,
        added: 0)

    case .failure:
      source = ContentBlockingSource(
        id: id, name: name, hash: missingHash, byteCount: 0, ruleCount: 0, added: 0)
    }

    return ContentBlockingCatalog.BuiltIn(
      source: source,
      read: {
        if case .failure(let failure) = meta { throw describe(failure) }

        switch StarterListResource.readAsset(searching: directories) {
        case .success(let data): return data
        case .failure(let failure): throw describe(failure)
        }
      })
  }

  private static func describe(_ failure: StarterListResource.Failure) -> ContentBlockingError {
    switch failure {
    case .missing: return .unreadable("the starter list is missing from this build of uniterm")
    case .tooLarge(let bytes): return .tooLarge(bytes: bytes)
    case .unreadable: return .unreadable("the starter list cannot be read")
    case .malformed(let reason):
      return .unreadable("the starter list's description is damaged: \(reason)")
    }
  }
}
