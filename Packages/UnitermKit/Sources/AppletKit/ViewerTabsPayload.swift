import Foundation

/// The saved form of a viewer pane that holds several tabs: an object with the tab list and the
/// selected index, and nothing else.
///
/// The envelope checks are the same for every viewer. The list holds a tab. The selection is a whole
/// number inside the list. Each entry has the shape of the viewer's single record, and the viewer
/// checks them with its own reader. One entry that fails refuses the whole payload, since dropping
/// it would lose a file the user opened.
public enum ViewerTabsPayload {
  /// The entries of a payload, still as trees, and the index selected.
  public struct Envelope: Sendable, Equatable {
    public let trees: [JSONValue]
    public let selected: Int
  }

  /// Splits a payload into its entries and its selection. `viewer` names the viewer in the error,
  /// such as "data viewer".
  public static func decode(_ payload: JSONValue, viewer: String) throws -> Envelope {
    guard case .object(let fields) = payload, case .array(let trees)? = fields["tabs"] else {
      throw AppletRestoreError.corrupt("\(viewer) description has no tab list")
    }

    guard !trees.isEmpty else {
      throw AppletRestoreError.corrupt("\(viewer) description has no tab")
    }

    guard case .number(let place)? = fields["selected"], place == place.rounded(), place >= 0,
      place < Double(trees.count)
    else { throw AppletRestoreError.corrupt("\(viewer) description selects no tab") }

    return Envelope(trees: trees, selected: Int(place))
  }

  /// The payload of a pane with several tabs.
  public static func encode(trees: [JSONValue], selected: Int) -> JSONValue {
    .object(["tabs": .array(trees), "selected": .number(Double(selected))])
  }
}
