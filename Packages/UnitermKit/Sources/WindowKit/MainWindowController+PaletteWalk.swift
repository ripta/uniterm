import AppKit
import AppletKit
import PaneModel

/// Where a command chosen in the palette runs.
enum PaletteWalk: Equatable {
  /// A uniterm command, or a command of the origin pane's own applet type. It runs in the origin.
  case own

  /// A command of another applet type, run in the nearest pane of its type outside every group a
  /// controller owns, and how many edges away that pane is.
  case walked(pane: NodeID, distance: Int)

  /// The pane the palette opened from has closed, so nothing can be measured from it.
  case originGone

  /// No pane of the command's type is in this window.
  case noPane

  /// Every pane of the command's type is inside a group a controller owns.
  case allControllerOwned
}

/// The resolver for palette commands. It measures from one origin pane with the pane tree's own
/// nearest order, the one meaning of "nearest" in the app, and filters through the window's user
/// candidate rule, so the palette and every open agree on what a controller's group keeps out. It
/// reads each pane's applet type and never asks a pane whether it can run the command.
///
/// A walker holds the tree as it was built. Build another to read the tree as it is now.
@MainActor
struct PaletteWalker {
  let controller: MainWindowController
  let originTypeID: String?

  private let order: [NodeID]?
  private let distances: [NodeID: Int]

  init(controller: MainWindowController, origin: NodeID, originTypeID: String?) {
    self.controller = controller
    self.originTypeID = originTypeID

    order = controller.paneArea.tree.nearestOrder(from: origin)
    distances = order == nil ? [:] : controller.paneArea.tree.edgeDistances(from: origin)
  }

  func walk(toType typeID: String) -> PaletteWalk {
    guard typeID != originTypeID else { return .own }
    guard let order else { return .originGone }

    guard order.contains(where: { controller.paneArea.applet(for: $0)?.typeID == typeID }) else {
      return .noPane
    }

    guard let pane = controller.userCandidates(appletTypeID: typeID, in: order).first else {
      return .allControllerOwned
    }

    return .walked(pane: pane, distance: distances[pane] ?? .max)
  }
}

extension MainWindowController {
  /// The applet type the palette's commands count as their own. While the origin pane lives it is
  /// that pane's type. Once the origin has closed it is the type recorded when the palette opened,
  /// so the rows of the origin's own type do not suddenly count as foreign.
  func paletteOriginTypeID(of origin: NodeID) -> String? {
    paneArea.applet(for: origin)?.typeID ?? paletteTargetTypeID
  }

  func paletteWalker(from origin: NodeID) -> PaletteWalker {
    PaletteWalker(
      controller: self, origin: origin, originTypeID: paletteOriginTypeID(of: origin))
  }

  /// A pane's name from the layout alone, such as "Terminal 2 of 2": its place among the panes of
  /// its applet type in reading order, controller-owned ones included. It never holds a tab title
  /// or any other text a program sets.
  func layoutName(of pane: NodeID) -> String? {
    guard let typeID = paneArea.applet(for: pane)?.typeID else { return nil }

    let same = paneArea.tree.paneIDs.filter { paneArea.applet(for: $0)?.typeID == typeID }

    guard let index = same.firstIndex(of: pane) else { return nil }

    return "\(appletName(of: typeID)) \(index + 1) of \(same.count)"
  }

  func appletName(of typeID: String) -> String {
    appletTypes.first { $0.typeID == typeID }?.displayName ?? typeID
  }

  /// Outlines the pane the selected row will run in, and clears the outline of the one before. A
  /// row that is not a foreign command, and no selection at all, outline nothing.
  func showPaletteOutline(for entry: PaletteEntry?) {
    let target = isPaletteVisible && entry?.kind == .command ? entry?.walkTarget : nil

    guard target != paletteOutlined else { return }

    if let old = paletteOutlined { paneArea.paneView(for: old)?.isPaletteTarget = false }

    paletteOutlined = target

    if let target { paneArea.paneView(for: target)?.isPaletteTarget = true }
  }

  /// Why a row has no pane to run in, in uniterm's own words. Applet commands declare no reason
  /// text, and the query never matches this one.
  static func noPaneReason(_ walk: PaletteWalk, typeName: String) -> String? {
    switch walk {
    case .noPane: "No \(typeName) pane in this window"
    case .allControllerOwned: "Every \(typeName) pane in this window belongs to a controller"
    case .own, .walked, .originGone: nil
    }
  }

  func postOriginGone(for title: String, origin name: String?) {
    let from = name.map { "the pane the palette opened from, \($0)," } ?? "the pane it was aimed at"

    statusCenter.post(
      level: .warning,
      text:
        "\u{201C}\(title)\u{201D} did not run, because \(from) has closed. "
        + "Focus a pane and try again.")
  }

  func postWalkMoved(for title: String, to name: String) {
    statusCenter.post(
      level: .warning,
      text:
        "\u{201C}\(title)\u{201D} now runs in \(name). Choose it again to run it there.")
  }

  func postNoPane(for title: String, reason: String) {
    statusCenter.post(
      level: .warning, text: "\u{201C}\(title)\u{201D} did not run. \(reason).")
  }
}
