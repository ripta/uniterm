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
  /// in a new pane of it. `type` is the file's content type, which a preparation reads by.
  case newPane(appletTypeID: String, startDirectory: String, type: String)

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
    switch await fileRouter(kind: kind).decisions(for: [file])[0] {
    case .refused(_, let refusal):
      return .refused(refusal.message(for: file))

    case .choose(_, let candidates, _, let type):
      return .ambiguous(Self.ambiguity(of: file, type: type, candidates: candidates))

    case .open(_, let typeID, let startDirectory, let type):
      if let named {
        guard OpenWalk.programDestination(appletTypeID: typeID, kind: .file, from: named) != nil
        else { return .notCapable(appletTypeID: typeID) }

        return .pane(appletTypeID: typeID, startDirectory: startDirectory)
      }

      guard !tabbedTypes.contains(typeID) else { return .notCapable(appletTypeID: typeID) }

      return .newPane(appletTypeID: typeID, startDirectory: startDirectory, type: type)
    }
  }

  /// True when a pane of the applet type loads a page.
  func loadsPages(_ typeID: String) -> Bool {
    pageLoadingTypes.contains(typeID)
  }
}
