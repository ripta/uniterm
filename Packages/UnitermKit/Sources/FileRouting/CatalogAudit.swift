import AppletKit
import Foundation

/// A fault in the set of applet declarations. A test fails on any of these.
public enum CatalogProblem: Sendable, Equatable {
  /// Two applets claim the same type at the same rank, so only a tiebreak could pick one.
  case sameRankClaim(type: String, rank: OpenRank, applets: [String])

  /// A declared type the system lacks and the host does not import.
  case unknownType(type: String, applet: String)

  /// An imported type that names no type it conforms to. A file of that type resolves to a
  /// dynamic type, which matches no declaration.
  case importedWithoutConformance(type: String, applet: String)

  /// An exported type that names no type it conforms to, for the same reason.
  case exportedWithoutConformance(type: String, applet: String)

  /// An applet declares `public.directory`. It must declare `public.folder`, so a package is not
  /// taken for a folder.
  case declaresDirectory(applet: String)

  /// Two applets claim the same URL scheme at the same rank, so only a tiebreak could pick one.
  case sameRankSchemeClaim(scheme: String, rank: OpenRank, applets: [String])

  /// A scheme a router could never read. It must start with a lowercase letter. It may hold only
  /// lowercase letters, digits, `+`, `-`, and `.`.
  ///
  /// `file` is never a scheme here. A `file:` URL is matched as a file, so a claim on it would
  /// never be read.
  case malformedScheme(scheme: String, applet: String)
}

public enum CatalogAudit {
  /// Checks a set of declarations. `imported` and `exported` are the host's own imported and
  /// exported types, each with the types it conforms to. A declared type is fine when the system
  /// declares it, or when the host imports or exports it with at least one conformance.
  public static func problems(
    in declarations: [AppletTypeDeclaration], types: any ContentTypeSystem,
    imported: [String: Set<String>] = [:], exported: [String: Set<String>] = [:]
  ) -> [CatalogProblem] {
    var problems: [CatalogProblem] = []
    var claimants: [String: [String]] = [:]

    for declaration in declarations {
      for opened in declaration.opens {
        let key = "\(opened.identifier)\u{0}\(opened.rank.rawValue)"
        claimants[key, default: []].append(declaration.typeID)

        if opened.identifier == "public.directory" {
          problems.append(.declaresDirectory(applet: declaration.typeID))
        }

        if types.isKnown(opened.identifier) { continue }

        if let conformances = exported[opened.identifier] {
          if conformances.isEmpty {
            problems.append(
              .exportedWithoutConformance(type: opened.identifier, applet: declaration.typeID))
          }
        } else if let conformances = imported[opened.identifier] {
          if conformances.isEmpty {
            problems.append(
              .importedWithoutConformance(type: opened.identifier, applet: declaration.typeID))
          }
        } else {
          problems.append(.unknownType(type: opened.identifier, applet: declaration.typeID))
        }
      }
    }

    for declaration in declarations {
      for opened in declaration.opens {
        let key = "\(opened.identifier)\u{0}\(opened.rank.rawValue)"

        guard let applets = claimants[key], Set(applets).count > 1,
          applets.first == declaration.typeID
        else { continue }

        problems.append(
          .sameRankClaim(type: opened.identifier, rank: opened.rank, applets: applets.sorted()))
      }
    }

    problems.append(contentsOf: schemeProblems(in: declarations))

    return problems
  }

  private static func schemeProblems(in declarations: [AppletTypeDeclaration]) -> [CatalogProblem] {
    var problems: [CatalogProblem] = []
    var claimants: [String: [String]] = [:]

    for declaration in declarations {
      for opened in declaration.schemes {
        claimants["\(opened.scheme)\u{0}\(opened.rank.rawValue)", default: []]
          .append(declaration.typeID)

        if !isWellFormed(opened.scheme) {
          problems.append(.malformedScheme(scheme: opened.scheme, applet: declaration.typeID))
        }
      }
    }

    for declaration in declarations {
      for opened in declaration.schemes {
        let key = "\(opened.scheme)\u{0}\(opened.rank.rawValue)"

        guard let applets = claimants[key], Set(applets).count > 1,
          applets.first == declaration.typeID
        else { continue }

        problems.append(
          .sameRankSchemeClaim(scheme: opened.scheme, rank: opened.rank, applets: applets.sorted()))
      }
    }

    return problems
  }

  private static func isWellFormed(_ scheme: String) -> Bool {
    guard scheme != "file", let first = scheme.unicodeScalars.first,
      ("a"..."z").contains(first)
    else { return false }

    return scheme.unicodeScalars.allSatisfy {
      ("a"..."z").contains($0) || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0)
    }
  }
}

/// Picks the applet type that opens a URL scheme. Rank alone decides: an owner beats an alternate.
/// Two claims at the top rank are a catalog fault a test catches, so at run time the first
/// declared wins.
public enum SchemeRouter {
  public static func appletTypeID(
    forScheme scheme: String, in declarations: [AppletTypeDeclaration]
  ) -> String? {
    let lowered = scheme.lowercased()

    for rank in [OpenRank.owner, .alternate] {
      let match = declarations.first { declaration in
        declaration.schemes.contains { $0.scheme == lowered && $0.rank == rank }
      }

      if let match { return match.typeID }
    }

    return nil
  }
}
