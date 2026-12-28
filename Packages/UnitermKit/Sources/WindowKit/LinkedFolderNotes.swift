import ControllerPackage
import ControllerTrust
import ScriptHost
import SourceAccess

/// What a sheet says of the links on the paths of the folders it asks about: why it asks again,
/// what trusting means for them, and which parts are links. A controller's review and a driver
/// package's launch prompt say it alike.
struct LinkedFolderNotes: Equatable, Sendable {
  /// The folders asked about, as written.
  var folders: [String]

  /// What the sheet's lookups found of them.
  var found: [String: FolderResolution]

  var askedAgain: [FolderAskedAgain]

  /// Whether the sheet offers to remember the folders.
  var canRemember: Bool

  /// The most reasons said above what trusting means, and the most characters of each name there.
  /// The sheet shows about eight lines before it scrolls, and its header takes three.
  private static let briefReasonCount = 1
  private static let briefNameLength = 40

  /// Every reason, with its names in full.
  var reasons: [String] { ControllerReviewText.askedAgainLines(askedAgain) }

  /// The first reason, with long names cut, and a count of the rest.
  var brief: [String] {
    let said = ControllerReviewText.askedAgainLines(askedAgain) { path in
      let name = LaunchApprovalText.escaped(path)

      guard name.count > Self.briefNameLength else { return name }

      return name.prefix(15) + "…" + name.suffix(Self.briefNameLength - 16)
    }
    let more = said.count - Self.briefReasonCount

    guard more > 0 else { return said }

    return said.prefix(Self.briefReasonCount) + ["And \(more) more, listed in full below."]
  }

  /// The links of the asked folders' paths, each with the folder it is on.
  private var links: [(folder: String, link: LinkPart)] {
    var seen: Set<String> = []
    var links: [(folder: String, link: LinkPart)] = []

    for folder in Set(folders).sorted() {
      for link in found[folder]?.links ?? [] where seen.insert(link.path).inserted {
        links.append((folder, link))
      }
    }

    return links
  }

  /// The links that a reason for asking again already names, with where they lead.
  private var namedByReasons: Set<String> {
    Set(
      askedAgain.compactMap { reason -> String? in
        if case .linked(_, let link, _) = reason { link.path } else { nil }
      })
  }

  /// What trusting means for the links. It stands above the lines that list them, so it says where
  /// to look unless the reasons over it named them all.
  var trustLines: [String] {
    let links = links

    guard !links.isEmpty, canRemember else { return [] }

    let named = namedByReasons
    let above = links.filter { named.contains($0.link.path) }.count
    let one = links.count == 1
    let which =
      if above == links.count {
        one ? "that link wherever it leads later." : "those links wherever they lead later."
      } else if above == 0 {
        one
          ? "the link named below, wherever it leads later."
          : "the links named below, wherever they lead later."
      } else {
        "the links this sheet names, wherever they lead later."
      }

    return ["If you trust this, uniterm keeps following " + which]
  }

  /// Which parts of the asked folders' paths are links. A link that a reason already names, with
  /// where it leads, is not named twice.
  var linkedPartLines: [String] {
    let named = namedByReasons

    return links.filter { !named.contains($0.link.path) }.map { folder, link in
      Self.isSystemLink(link)
        ? "The folder \(LaunchApprovalText.escaped(folder)) leads through the system's "
          + "\(link.path) link."
        : ControllerReviewText.linkSentence(link, on: folder, isNew: false) + "."
    }
  }

  /// Whether this is one of macOS's own links, such as `/tmp`.
  private static func isSystemLink(_ link: LinkPart) -> Bool {
    ["/tmp", "/var", "/etc"].contains(link.path) && link.target == "/private" + link.path
  }
}

extension ControllerReview {
  var folderNotes: LinkedFolderNotes {
    LinkedFolderNotes(
      folders: requested.flatMap(\.linkedFolders), found: folders, askedAgain: askedAgain,
      canRemember: canRemember)
  }
}
