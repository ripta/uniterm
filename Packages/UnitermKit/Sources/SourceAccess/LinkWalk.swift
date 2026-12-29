import Darwin
import Foundation

/// A part of a written path that is a link.
public struct LinkPart: Hashable, Sendable, Comparable {
  /// The written path up to and including the link.
  public let path: String

  /// Where the link leads, with every link on the way followed, or nil when nothing there can be
  /// opened.
  public let target: String?

  public init(path: String, target: String?) {
    self.path = path
    self.target = target
  }

  public static func < (first: LinkPart, second: LinkPart) -> Bool {
    (first.path, first.target ?? "") < (second.path, second.target ?? "")
  }
}

/// Finds which parts of a written path are links, one part at a time.
///
/// Each part is looked at without following it, in the folder the parts before it led to, which has
/// no link in it. A part that is a link is then followed as far as it goes. The links inside its
/// target are part of where it leads, so they are no parts of the written path.
///
/// Whoever walks asks the file system: look at `next`, then say what stands there.
public struct LinkWalk {
  public static let changedReason = "The folder changed while it was looked at."

  private let names: [String]
  private var index = 0
  private var current = ""
  private var end: FileIdentity?
  private var isCutShort = false
  private var unreached: String?
  public private(set) var links: [LinkPart] = []

  public init?(_ folder: String) {
    guard let names = PathComparison.plainComponents(of: folder) else { return nil }

    self.names = names
  }

  /// The path to look at, following no link, or nil when the walk is over.
  public var next: String? {
    isCutShort || index == names.count ? nil : current + "/" + names[index]
  }

  /// What stands at `next` is no link, and is the file `identity`.
  public mutating func passed(_ identity: FileIdentity) {
    current += "/" + names[index]
    end = identity
    index += 1
  }

  /// What stands at `next` is a link that leads to `target`, a real path and the file there, or
  /// nil when nothing there can be opened.
  public mutating func linked(to target: (path: String, identity: FileIdentity)?) {
    links.append(LinkPart(path: written(through: index), target: target?.path))

    guard let target else {
      isCutShort = true

      if index + 1 < names.count { unreached = written(through: index + 1) }

      return
    }

    current = target.path == "/" ? "" : target.path
    end = target.identity
    index += 1
  }

  /// Nothing stands at `next`.
  public mutating func missing() {
    isCutShort = true
    unreached = written(through: index)
  }

  /// What the folder is when the link at `next` could not be followed, which ends the walk.
  public func unfollowed(_ reason: String) -> FolderResolution {
    .unfollowed(reason, links: links + [LinkPart(path: written(through: index), target: nil)])
  }

  private func written(through index: Int) -> String {
    "/" + names[...index].joined(separator: "/")
  }

  /// What the folder is, once the walk is over. `opened` is what opening the whole path, links
  /// followed, gave, and `identity` the file it opened. One that is not the file the walk ended at
  /// means that a part changed between the two, and nothing is concluded from either. So the real
  /// path returned is that of a folder whose links were seen.
  ///
  /// Files are compared, not spellings, since each volume on a path tells names apart its own way.
  public func conclude(_ opened: FolderResolution, identity: FileIdentity?) -> FolderResolution {
    switch opened {
    case .unchecked, .unfollowed, .notUTF8:
      return opened

    case .real(let path, let comparison, let isFolder, _):
      // The root has no parts, so there is nothing that could have changed.
      guard !isCutShort, names.isEmpty || identity == end else {
        return .unchecked(Self.changedReason)
      }

      return .real(path: path, comparison: comparison, isFolder: isFolder, links: links)

    case .gone, .missing:
      guard !links.isEmpty || unreached != nil else { return .gone }

      return .missing(links: links, unreached: unreached)
    }
  }
}
