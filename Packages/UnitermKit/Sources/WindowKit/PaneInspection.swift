import AppletKit
import ControllerPackage
import Foundation
import LayoutKit
import PaneModel

/// One value the Pane Inspector shows, under a label the panel draws.
///
/// The value is raw. The drawing escapes it and caps it, and Copy puts the whole raw value on the
/// pasteboard.
struct InspectorField: Equatable, Sendable, Identifiable {
  enum Value: Equatable, Sendable {
    /// Text a program may have set.
    case text(String)

    /// A JSON value, such as a description's payload.
    case json(JSONValue)

    /// The bytes a layout file held, which may not be UTF-8.
    case bytes(Data)

    /// The undo-only part of a description. It is encoded to JSON off the main thread.
    case undo(AppletUndoState)

    /// A statement the panel itself makes, such as "none". Never program text.
    case note(String)
  }

  /// Stable across reads, so a redraw keeps the field's cell.
  let id: String

  /// Drawn by the panel, in a cell no program text reaches.
  let label: String

  let value: Value
}

/// A run of fields under a heading the panel draws.
struct InspectorSection: Equatable, Sendable, Identifiable {
  let id: String
  let heading: String
  let fields: [InspectorField]

  /// A tab section can collapse. The pane's own sections cannot.
  let isCollapsible: Bool

  /// Whether a collapsible section shows its fields now. The expansion rule decides it, so the
  /// panel draws exactly the tabs whose sections the snapshot read.
  let isExpanded: Bool

  init(
    id: String, heading: String, fields: [InspectorField], isCollapsible: Bool = false,
    isExpanded: Bool = true
  ) {
    self.id = id
    self.heading = heading
    self.fields = fields
    self.isCollapsible = isCollapsible
    self.isExpanded = isExpanded
  }
}

/// Everything the panel shows for its target at one moment. Two equal inspections draw the same,
/// so a poll that reads an equal one redraws nothing.
struct PaneInspection: Equatable, Sendable {
  enum State: Equatable, Sendable {
    /// No window is open, so there is nothing to follow.
    case noWindow

    /// The target's window or pane is gone. The panel never moves to another one.
    case gone(window: UInt64, pane: NodeID)

    case shown(window: UInt64, pane: NodeID)
  }

  let state: State
  let sections: [InspectorSection]

  static let empty = PaneInspection(state: .noWindow, sections: [])

  static func gone(window: UInt64, pane: NodeID) -> PaneInspection {
    PaneInspection(state: .gone(window: window, pane: pane), sections: [])
  }
}

extension PaneInspection {
  /// The fields of a snapshot that read every field the panel shows. A caller asking for less
  /// builds a smaller inspection, and a field it did not read traps in a debug build.
  static let readFields: PaneSnapshot.Fields = .all

  /// Builds the inspection of a snapshot that read `readFields`.
  ///
  /// A picked tab starts expanded, whether or not it is selected. A picked tab the applet no longer
  /// publishes adds a note that says so, and the pane's own sections still show. `overrides` are
  /// the tab sections the user opened or closed by hand. The snapshot must have read the tab
  /// sections of the same expansion.
  static func build(
    from snapshot: PaneSnapshot, pickedTab: AppletTabID? = nil, overrides: [String: Bool] = [:]
  ) -> PaneInspection {
    var sections = [paneSection(snapshot)]

    sections.append(contentsOf: appletSections(snapshot.paneSections))

    if let pickedTab, !snapshot.tabs.all.contains(where: { $0.id == pickedTab }) {
      sections.append(
        InspectorSection(
          id: "picked-tab-gone", heading: "Picked tab",
          fields: [note("picked-tab-gone-note", "Picked tab", "The picked tab is gone")]))
    }

    sections.append(contentsOf: controllerSections(snapshot.controllerRows))
    sections.append(paneMarkerSection(snapshot))
    sections.append(descriptionSection(snapshot))
    sections.append(
      contentsOf: tabSections(
        snapshot, expansion: TabExpansion(overrides: overrides, picked: pickedTab)))

    assert(
      Set(sections.flatMap(\.fields).map(\.id)).count == sections.flatMap(\.fields).count,
      "two inspector fields share an ID")

    return PaneInspection(
      state: .shown(window: snapshot.window, pane: snapshot.pane), sections: sections)
  }

  private static func text(_ id: String, _ label: String, _ value: String) -> InspectorField {
    InspectorField(id: id, label: label, value: .text(value))
  }

  private static func note(_ id: String, _ label: String, _ value: String) -> InspectorField {
    InspectorField(id: id, label: label, value: .note(value))
  }

  private static func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }

  private static func paneSection(_ snapshot: PaneSnapshot) -> InspectorSection {
    var fields = [
      text("window", "Window", String(snapshot.window)),
      text("node", "Pane node ID", String(snapshot.pane.rawValue)),
      text("type", "Applet type", snapshot.typeID),
      note("focused", "Focused", yesNo(snapshot.isFocused)),
      text("access", "Access mode", snapshot.control.access.rawValue),
      text("driver", "Driver kind", snapshot.control.driver.rawValue),
      text("generation", "Control generation", String(snapshot.control.generation)),
      text(
        "group-owner", "Group owner",
        snapshot.groupOwner.map(\.description) ?? "none"),
    ]

    if let record = snapshot.groupRecord {
      fields.append(text("group-record", "Group's saved controller", record.inspectorLine))
    }

    if let request = snapshot.pendingAdoption {
      fields.append(
        text(
          "adoption", "Pending adoption request",
          "connection \(request.connection), controller name \(request.facts.name), "
            + "\(request.facts.identity.inspectorLine), selector \(request.selector)"))
    }

    if let intent = snapshot.controlIntent, !intent.isReadable {
      fields.append(
        text(
          "intent", "Saved control intent",
          "kept as written, this version of uniterm cannot read it"))
    } else if let intent = snapshot.controlIntent {
      fields.append(
        text(
          "intent", "Saved control intent",
          "\(intent.access.rawValue), \(intent.driver.rawValue) driver"
            + (intent.exec == nil ? "" : ", with a saved launch declaration")))
    }

    fields += [
      text("title", "Title", snapshot.title),
      InspectorField(
        id: "segments", label: "Status segments",
        value: .json(
          .array(
            snapshot.segments.map { segment in
              .object([
                "symbol": segment.symbolName.map(JSONValue.string) ?? .null,
                "text": segment.text.map(JSONValue.string) ?? .null,
                "style": .string("\(segment.style)"),
              ])
            }))),
      note("running", "Running something", yesNo(snapshot.isRunningSomething)),
      InspectorField(
        id: "running-labels", label: "Running labels",
        value: .json(.array(snapshot.runningLabels.map(JSONValue.string)))),
      text(
        "unsaved", "Unsaved work",
        snapshot.unsavedWork.isEmpty
          ? "none" : snapshot.unsavedWork.map(\.label).joined(separator: ", ")),
      text(
        "saving", "Saves under way",
        snapshot.savesUnderWay.isEmpty
          ? "none" : snapshot.savesUnderWay.map(\.label).joined(separator: ", ")),
      text("directory", "Current directory", snapshot.currentDirectory ?? "none"),
      InspectorField(
        id: "closed-stamps", label: "Closed tab stamps",
        value: .json(.array(snapshot.closedTabStamps.map { .number(Double($0)) }))),
    ]

    return InspectorSection(id: "pane", heading: "Pane", fields: fields)
  }

  static func controllerSections(_ rows: [ControllerRow]) -> [InspectorSection] {
    guard !rows.isEmpty else {
      return [
        InspectorSection(
          id: "controllers", heading: "Controllers",
          fields: [note("none", "Controllers", "none")])
      ]
    }

    return rows.enumerated().map { index, row in
      InspectorSection(
        id: "controller-\(row.owner)", heading: "Controller \(index + 1) of \(rows.count)",
        fields: controllerFields(row))
    }
  }

  /// The label of a controller row says what uniterm verified. A claim never reads as verified.
  static func standing(of row: ControllerRow) -> String {
    switch row.kind {
    case .package: return "Verified controller package"
    case .scriptFile(let identity):
      return identity.keyFingerprint == nil
        ? "Unsigned script file: its ID is a claim, its version digest is the file's"
        : "Signed script file"
    case .directClient: return "Direct client: not verified, its identity is a claim"
    case .plainScript: return "Plain script: no run, not verified"
    case .driverPackage: return "Driver from a verified package"
    case .bareDriver: return "Driver from an executable: not verified"
    }
  }

  private static func controllerFields(_ row: ControllerRow) -> [InspectorField] {
    let key = "controller-\(row.owner)"

    var fields = [
      note("\(key)-standing", "Standing", standing(of: row)),
      text("\(key)-owner", "Owner", row.owner.description),
    ]

    if let name = row.claimedName {
      fields.append(text("\(key)-name", "Name (the controller's own claim)", name))
    }

    if case .bareDriver(let program?) = row.kind {
      fields.append(text("\(key)-program", "Program", program))
    }

    if let identity = row.identity {
      let verified = row.isVerified

      fields += [
        text("\(key)-id", verified ? "Package ID" : "ID (a claim)", identity.id),
        text("\(key)-version", "Version digest", identity.version),
        text(
          "\(key)-key", "Signing key",
          identity.keyFingerprint ?? "none (unsigned)"),
      ]
    }

    return fields
  }

  private static func descriptionSection(_ snapshot: PaneSnapshot) -> InspectorSection {
    guard let description = snapshot.description else {
      return InspectorSection(
        id: "description", heading: "Description",
        fields: [note("description-none", "Description", "none")])
    }

    var fields = [
      text("description-type", "Type", description.type),
      text("description-version", "Version", String(description.version)),
      InspectorField(
        id: "description-payload", label: "Payload", value: .json(description.payload)),
    ]

    if let undo = description.undoState {
      fields.append(
        InspectorField(id: "description-undo", label: "Undo-only part", value: .undo(undo)))
    } else {
      fields.append(note("description-undo", "Undo-only part", "none"))
    }

    if let verbatim = description.verbatim {
      fields.append(
        InspectorField(id: "description-verbatim", label: "Verbatim bytes", value: .bytes(verbatim))
      )
    } else {
      fields.append(note("description-verbatim", "Verbatim bytes", "none"))
    }

    return InspectorSection(id: "description", heading: "Description", fields: fields)
  }

  /// The ID of the section that shows a tab. The panel keeps a hand toggle under it.
  static func tabSectionID(_ tab: AppletTabID) -> String { "tab-\(tab)" }

  /// The sections an applet publishes at pane level, each under its own ID so a field never shares
  /// an ID with the host's.
  private static func appletSections(_ sections: [AppletInspectionSection]) -> [InspectorSection] {
    sections.map { section in
      let key = "applet-\(section.id)"

      return InspectorSection(
        id: key, heading: section.heading,
        fields: section.fields.map { appletField($0, id: "\(key)-\($0.id)", label: $0.label) })
    }
  }

  private static func appletField(_ field: AppletInspectionField, id: String, label: String)
    -> InspectorField
  {
    switch field.value {
    case .text(let text): return InspectorField(id: id, label: label, value: .text(text))
    case .json(let json): return InspectorField(id: id, label: label, value: .json(json))
    case .flag(let flag): return note(id, label, yesNo(flag))
    case .none: return note(id, label, "none")
    }
  }

  /// The markers beside the pane's badge, as the window draws them. It lists raw state and draws
  /// no indicator.
  private static func paneMarkerSection(_ snapshot: PaneSnapshot) -> InspectorSection {
    InspectorSection(
      id: "pane-markers", heading: "Markers beside the badge",
      fields: markerFields(
        AppletMarkerSet(snapshot.paneMarkers), key: "pane-level", rows: snapshot.controllerRows))
  }

  /// A marker's raw state: its kind, its actions, and what it names. The kind and the actions are
  /// the host's own words. The grants and the names are what the applet and the window published,
  /// so each shows as a list the panel labels a claim, and a separator in a name cannot forge an
  /// entry.
  ///
  /// A grant shows its standing beside it, joined by the host-minted grant string and never by a
  /// name. A grant no controller of the pane holds now says so.
  static func markerFields(_ markers: AppletMarkerSet, key: String, rows: [ControllerRow])
    -> [InspectorField]
  {
    guard !markers.isEmpty else { return [note("\(key)-markers", "Markers", "none")] }

    var fields: [InspectorField] = []

    for marker in markers.ordered {
      let base = "\(key)-marker-\(marker.kind.rawValue)"

      fields.append(text(base, "Marker", marker.kind.rawValue))

      if !marker.kind.possibleActions.isEmpty {
        fields.append(
          InspectorField(
            id: "\(base)-actions", label: "Marker actions",
            value: .json(.array(marker.actions.map { .string($0.rawValue) }))))
      }

      if marker.kind == .authority {
        let grants = marker.owners.map(\.grant).sorted()

        fields.append(
          InspectorField(
            id: "\(base)-grants", label: "Authority: grants (as the applet published them)",
            value: .json(.array(grants.map(JSONValue.string)))))

        for (index, grant) in grants.enumerated() {
          let row = rows.first { $0.owner.description == grant }

          fields.append(
            note(
              "\(base)-grant-\(index)-standing", "Grant \(index + 1) standing",
              row.map(standing(of:)) ?? "Not a controller of this pane now"))
        }
      }

      if marker.kind == .chip {
        fields.append(
          InspectorField(
            id: "\(base)-names",
            label: "Chip: controller names (claims, as the badge shows them)",
            value: .json(.array(marker.controllers.map(JSONValue.string)))))
      }
    }

    return fields
  }

  private static func tabSections(_ snapshot: PaneSnapshot, expansion: TabExpansion)
    -> [InspectorSection]
  {
    let tabs = snapshot.tabs
    let applet = snapshot.tabSections

    return tabs.all.enumerated().map { index, tab in
      let key = tabSectionID(tab.id)
      let isSelected = tab.id == tabs.selected
      let isPicked = tab.id == expansion.picked
      let isOpen = expansion.isOpen(tab.id, selected: tabs.selected)

      let marks = [isSelected ? "selected" : nil, isPicked ? "picked" : nil].compactMap { $0 }
      let suffix = marks.isEmpty ? "" : " (\(marks.joined(separator: ", ")))"

      var fields = [
        text("\(key)-id", "Tab ID", tab.id.description),
        text("\(key)-title", "Title", tab.title),
        InspectorField(
          id: "\(key)-details", label: "Details",
          value: .json(.array(tab.details.map(JSONValue.string)))),
        note("\(key)-selected", "Selected", yesNo(isSelected)),
      ]

      fields += markerFields(tab.markers, key: key, rows: snapshot.controllerRows)

      for section in applet[tab.id] ?? [] {
        for field in section.fields {
          fields.append(
            appletField(
              field, id: "\(key)-applet-\(section.id)-\(field.id)",
              label: "\(section.heading): \(field.label)"))
        }
      }

      return InspectorSection(
        id: key, heading: "Tab \(index + 1)\(suffix)", fields: fields, isCollapsible: true,
        isExpanded: isOpen)
    }
  }
}

extension SavedGroupRecord {
  /// The record as one line of raw strings. The inspector escapes it when it draws.
  fileprivate var inspectorLine: String {
    guard isReadable else { return "kept as written, this version of uniterm cannot read it" }

    return "\(artifact) \(kind) \(id.map { "\($0) " } ?? "")\(value)"
  }
}

extension ControllerIdentity {
  fileprivate var inspectorLine: String {
    "\(artifact.rawValue) \(controllerID), version \(version), key \(keyFingerprint ?? "none")"
  }
}
