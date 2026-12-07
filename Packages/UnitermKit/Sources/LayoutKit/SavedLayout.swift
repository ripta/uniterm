import AppletKit
import CoreGraphics
import Foundation
import PaneModel

/// The control a pane had when the layout was saved. It is inert intent: a restored pane starts
/// disconnected with no driver whatever this says, and the user enables it again by hand.
///
/// An exec declaration saves its argv, its directory, and the names of the environment keys it
/// needs. It never saves an environment value, an approval, or a process, so a restored exec pane
/// runs nothing until the user chooses Run.
public struct SavedPaneControl: Sendable, Equatable {
  public var access: PaneAccessMode
  public var driver: PaneDriverKind
  public var exec: ExecDeclaration?

  public init(access: PaneAccessMode, driver: PaneDriverKind, exec: ExecDeclaration? = nil) {
    self.access = access
    self.driver = exec == nil ? driver : .exec
    self.exec = exec
  }

  public static let disconnected = SavedPaneControl(access: .disconnected, driver: .none)
}

/// The controller a saved group last belonged to, as the strings the layout file holds. It is a
/// hint for matching and display. It grants nothing. A group saved without one is never offered to
/// a controller that asks to reclaim it.
///
/// The fields mirror a remembered approval's selector. `artifact` is `package`, `file`, or `driver`.
/// `kind` is `version` or `identity`. `id` is the controller ID, and a file version has none.
/// `value` is the version digest or the key fingerprint.
public struct SavedGroupRecord: Sendable, Equatable {
  public var artifact: String
  public var kind: String
  public var id: String?
  public var value: String

  public init(artifact: String, kind: String, id: String?, value: String) {
    self.artifact = artifact
    self.kind = kind
    self.id = id
    self.value = value
  }
}

/// A pane, a split, or a group, as the layout file holds it.
///
/// A group keeps its structure, its source, and its members as placement metadata. It has no
/// owner, since an owner is a live connection that a file cannot hold. Its record names the
/// controller that held it last, as a hint.
public indirect enum SavedNode: Sendable, Equatable {
  case pane(id: NodeID, applet: AppletDescription, control: SavedPaneControl)
  case split(id: NodeID, axis: Axis, children: [SavedChild])
  case group(
    id: NodeID, source: NodeID?, members: [NodeID], record: SavedGroupRecord?, node: SavedNode)

  /// A group saved with no record.
  public static func group(
    id: NodeID, source: NodeID?, members: [NodeID], node: SavedNode
  ) -> SavedNode {
    .group(id: id, source: source, members: members, record: nil, node: node)
  }

  /// A pane saved with no control intent.
  public static func pane(id: NodeID, applet: AppletDescription) -> SavedNode {
    .pane(id: id, applet: applet, control: .disconnected)
  }

  /// The IDs of every node under this one, in file order.
  var allIDs: [NodeID] {
    switch self {
    case .pane(let id, _, _):
      return [id]

    case .split(let id, _, let children):
      return [id] + children.flatMap { $0.node.allIDs }

    case .group(let id, _, _, _, let node):
      return [id] + node.allIDs
    }
  }

  /// The IDs of the panes under this node, in reading order.
  public var paneIDs: [NodeID] {
    switch self {
    case .pane(let id, _, _): return [id]
    case .split(_, _, let children): return children.flatMap { $0.node.paneIDs }
    case .group(_, _, _, _, let node): return node.paneIDs
    }
  }
}

public struct SavedChild: Sendable, Equatable {
  public var node: SavedNode
  public var weight: Double

  public init(node: SavedNode, weight: Double) {
    self.node = node
    self.weight = weight
  }
}

/// One window of the saved layout.
public struct SavedWindow: Sendable, Equatable {
  /// The window's frame in screen coordinates.
  public var frame: CGRect

  /// The frame of the screen the window was on, when it was on one.
  public var screen: CGRect?

  public var tree: SavedNode

  /// The pane that had focus, when it is a pane of the tree.
  public var focusedPane: NodeID?

  /// The largest node ID the window's tree ever handed out. A restored tree starts its allocator
  /// from it, so an ID that was retired before the quit is never issued again. A closed pane is not
  /// in the file, and its ID stays below the mark. Each window has its own tree and so its own mark.
  public var highWaterMark: UInt64

  public init(
    frame: CGRect, screen: CGRect?, tree: SavedNode, focusedPane: NodeID?, highWaterMark: UInt64
  ) {
    self.frame = frame
    self.screen = screen
    self.tree = tree
    self.focusedPane = focusedPane
    self.highWaterMark = max(highWaterMark, tree.allIDs.map(\.rawValue).max() ?? 0)
  }
}

/// Everything the layout file holds: the windows.
public struct SavedLayout: Sendable, Equatable {
  public var windows: [SavedWindow]

  public init(windows: [SavedWindow]) {
    self.windows = windows
  }
}
