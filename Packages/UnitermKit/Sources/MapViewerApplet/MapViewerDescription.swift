import AppletKit
import Foundation
import GeoData
import PathNames

/// The restorable state of a map viewer.
///
/// It is inert. It holds no pin: a pin lives in the document the pane edits, and unsaved pins ride
/// in the undo-only part of the description, never in this payload.
public struct MapViewerDescription: Codable, Equatable, Sendable {
  public static let typeID = "map-viewer"

  /// The version of a pane with one tab: that tab's record, as an older build reads it.
  public static let baseVersion = 1

  /// The version of a pane with several tabs: an object that holds only the tabs and the selection.
  /// Each entry has the shape of a version 1 record.
  public static let tabsVersion = 2

  /// The newest version this build reads and writes.
  public static let currentVersion = tabsVersion

  /// The directory the pane started in. An empty pane reports it as its current directory.
  public var startDirectory: String?

  /// The part of the globe the map shows. Absent until the map has shown one.
  public var region: GeoRegion?

  public var style: MapStyle

  /// The palette accent token the file's pins take when they name none. Absent until a file loads.
  /// A name that is not an accent token reads as the layer's first default, and is stored again
  /// when a file loads.
  public var fileAccent: String?

  /// The file's absolute path, as the user named it.
  public var path: String?

  /// A macOS bookmark of the file. It finds the file after a move or a rename.
  public var bookmark: Data?

  public init(
    startDirectory: String? = nil, region: GeoRegion? = nil, style: MapStyle = .standard,
    fileAccent: String? = nil, path: String? = nil, bookmark: Data? = nil
  ) {
    self.startDirectory = startDirectory
    self.region = region
    self.style = style
    self.fileAccent = fileAccent
    self.path = path
    self.bookmark = bookmark
  }

  private enum CodingKeys: String, CodingKey {
    case startDirectory
    case region
    case style
    case fileAccent
    case path
    case bookmark
  }

  /// A key absent from the stored payload takes its default, so a description written before a
  /// source filled a field still reads.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    startDirectory = try container.decodeIfPresent(String.self, forKey: .startDirectory)
    region = try container.decodeIfPresent(GeoRegion.self, forKey: .region)
    style = try container.decodeIfPresent(MapStyle.self, forKey: .style) ?? .standard
    fileAccent = try container.decodeIfPresent(String.self, forKey: .fileAccent)
    path = try container.decodeIfPresent(String.self, forKey: .path)
    bookmark = try container.decodeIfPresent(Data.self, forKey: .bookmark)
  }

  public func appletDescription() throws -> AppletDescription {
    AppletDescription(
      type: Self.typeID, version: Self.baseVersion, payload: try JSONValue(encoding: self))
  }

  /// Reads the record of a pane with one tab. A description of another type, a newer version, or a
  /// shape that does not decode is refused, and the caller keeps the original. An unknown style is
  /// not damage and reads as the standard map. A pane with several tabs reads through
  /// `MapViewerPane`.
  public static func decode(_ description: AppletDescription) throws -> MapViewerDescription {
    guard description.type == typeID else {
      throw AppletRestoreError.wrongType(expected: typeID, found: description.type)
    }

    guard description.version <= baseVersion else {
      throw AppletRestoreError.newerVersion(found: description.version, supported: baseVersion)
    }

    return try decode(entry: description.payload)
  }

  /// Reads one tab's record: a version 1 payload, or one entry of a version 2 payload. The checks
  /// are the same, and one entry that fails them refuses the whole pane.
  public static func decode(entry payload: JSONValue) throws -> MapViewerDescription {
    let decoded: MapViewerDescription
    do {
      decoded = try payload.decoded(as: MapViewerDescription.self)
    } catch {
      throw AppletRestoreError.corrupt("map viewer description: \(error)")
    }

    if let path = decoded.path, !PathNames.isAbsolute(path) {
      throw AppletRestoreError.corrupt("map viewer description names a relative path")
    }

    if let start = decoded.startDirectory, !PathNames.isAbsolute(start) {
      throw AppletRestoreError.corrupt("map viewer description starts in a relative path")
    }

    return decoded
  }
}

/// What a closed tab keeps for Reopen: the record, and the pins it held that its file did not. The
/// pins are the edited bytes, the bytes the edits were made over, and the file they belong to.
struct MapClosedRecord: Codable, Equatable, Sendable {
  var record: MapViewerDescription
  var unsaved: UnsavedPins?
}

/// A map viewer pane as its saved description holds it: the tabs in order and the selected one.
///
/// A pane with one tab is that tab's record itself at version 1, so an older build reads it. A pane
/// with several tabs is version 2, an object that holds only `tabs` and `selected`. One entry that
/// fails the checks refuses the whole payload, since dropping it would lose a file the user opened.
///
/// The restore step builds this off the main thread. Each entry keeps the tree it was read from, so
/// a tab that is never selected saves exactly what it was given. The unsaved pins of the tab that
/// was shown come from the undo-only part, which a layout file never holds.
struct MapViewerPane: Sendable {
  var tabs: [MapRestoreValue]
  var selected: Int
  var closed: [ClosedTab]

  typealias ClosedTab = ClosedViewerTab<MapClosedRecord>

  /// The undo-only part of a description. A tab that closed with unsaved pins keeps them here, and
  /// so does the pane's one dirty tab.
  struct UndoState: Codable, Equatable, Sendable {
    var closedTabs: [ClosedTab]

    /// The pins of tabs with unsaved edits, by the tab's position in the list.
    var unsaved: [String: UnsavedPins]?
  }

  init(_ description: AppletDescription) throws {
    typealias Description = MapViewerDescription

    guard description.type == Description.typeID else {
      throw AppletRestoreError.wrongType(expected: Description.typeID, found: description.type)
    }

    guard description.version <= Description.currentVersion else {
      throw AppletRestoreError.newerVersion(
        found: description.version, supported: Description.currentVersion)
    }

    let undo = description.undoState?.value(as: UndoState.self)

    closed = ClosedViewerTabs(undo?.closedTabs ?? []).items

    switch description.version {
    case Description.baseVersion:
      tabs = [try Self.entry(description.payload)]
      selected = 0

    case Description.tabsVersion:
      let envelope = try ViewerTabsPayload.decode(description.payload, viewer: "map viewer")

      tabs = try envelope.trees.map { try Self.entry($0) }
      selected = envelope.selected

    default:
      throw AppletRestoreError.corrupt("map viewer description has version \(description.version)")
    }

    if let held = undo?.unsaved {
      for (key, pins) in held {
        if let position = Int(key), tabs.indices.contains(position) {
          tabs[position].unsaved = pins
        }
      }
    } else if let pins = MapTab.unsavedPins(in: description), tabs.indices.contains(selected) {
      tabs[selected].unsaved = pins
    }
  }

  /// The undo-only part for these tabs, or nil when there is nothing for undo to bring back.
  static func undoPart(closed: [ClosedTab], unsaved: [Int: UnsavedPins]) -> UndoState? {
    guard !closed.isEmpty || !unsaved.isEmpty else { return nil }

    return UndoState(
      closedTabs: closed,
      unsaved: unsaved.isEmpty
        ? nil : Dictionary(uniqueKeysWithValues: unsaved.map { (String($0.key), $0.value) }))
  }

  private static func entry(_ tree: JSONValue) throws -> MapRestoreValue {
    MapRestoreValue(record: try MapViewerDescription.decode(entry: tree), tree: tree)
  }
}
