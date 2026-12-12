import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel

/// Where a program's open of one file may go. The router only says. It asks nothing, posts nothing,
/// and makes nothing, so the caller checks every power before any effect.
enum ProgramFileRoute: Equatable {
  /// The named pane takes the file as a tab.
  case pane(appletTypeID: String, startDirectory: String)

  /// No pane was named, and the winning applet never takes a file in place, so the file may open
  /// in a new pane of it.
  case newPane(appletTypeID: String, startDirectory: String)

  /// The named pane does not take the file, or no pane was named and the winning applet takes a
  /// file only in a pane the program would have to name.
  case notCapable(appletTypeID: String)

  /// Several applets win the file equally. A program's open never asks which.
  case ambiguous(String)

  /// No applet opens the file.
  case refused(String)
}

extension RoutedOpener {
  /// Decides where a program's open of one file goes, with no walk and no question.
  ///
  /// A saved per-type choice holds, as it does for the user's open.
  ///
  /// `kind` is what the scoped open already found, so the router does not look at the path again.
  ///
  /// A named pane that does not take the file never falls through to a new pane.
  func programFileRoute(
    _ file: URL, kind: FileKind, into named: RouteAnchor?
  ) async -> ProgramFileRoute {
    let router = FileRouter(
      declarations: declarations, types: types, savedChoices: store.choices(),
      pathKind: { _ in .success(kind) })

    switch await router.decisions(for: [file])[0] {
    case .refused(_, let refusal):
      return .refused(refusal.message(for: file))

    case .choose(_, let candidates, _, let type):
      let refusal = RouteRefusal.ambiguous(type: type, applets: candidates.map(\.displayName))

      return .ambiguous(refusal.message(for: file))

    case .open(_, let typeID, let startDirectory, _):
      if let named {
        guard OpenWalk.programDestination(appletTypeID: typeID, kind: .file, from: named) != nil
        else { return .notCapable(appletTypeID: typeID) }

        return .pane(appletTypeID: typeID, startDirectory: startDirectory)
      }

      guard !tabbedTypes.contains(typeID) else { return .notCapable(appletTypeID: typeID) }

      return .newPane(appletTypeID: typeID, startDirectory: startDirectory)
    }
  }

  /// True when a pane of the applet type loads a page.
  func loadsPages(_ typeID: String) -> Bool {
    pageLoadingTypes.contains(typeID)
  }

  /// Makes the applet a routed file opens in, through the applet's own source factory.
  func makeApplet(for file: URL, typeID: String, startDirectory: String) throws -> any Applet {
    guard let factory = factories[typeID] else {
      throw RoutedOpenFailure(
        "\u{201C}\(file.lastPathComponent)\u{201D} has no applet to open it.")
    }

    return try factory(file, startDirectory)
  }
}

/// A failure whose text is already a sentence for the caller.
struct RoutedOpenFailure: LocalizedError {
  let text: String

  init(_ text: String) { self.text = text }

  var errorDescription: String? { text }
}
