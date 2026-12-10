import AppletKit

extension DataViewerApplet {
  /// The file and the view of it the pane shows, as the pane stores them. A pane that shows another
  /// document aside also reports the one its own record holds. A pane with several tabs reports each
  /// tab's own section through `inspectionSections(of:)`, and names its tab count here.
  public func inspectionSections() -> [AppletInspectionSection] {
    guard tabs.count > 1 else { return [Self.inspectionSection(of: selected)] }

    return [
      AppletInspectionSection(
        id: "data-viewer", heading: "Data viewer",
        fields: [.text("tabs", "Tabs", "\(tabs.count)")])
    ]
  }

  static func inspectionSection(of tab: DataTab) -> AppletInspectionSection {
    let shown = tab.displayed

    return AppletInspectionSection(
      id: "data-viewer", heading: "Data viewer",
      fields: [
        .text("path", "File", shown.path),
        .text("sheet", "Sheet", shown.sheet),
        .encoded("sort", "Sort", shown.sort),
        .text("filter", "Filter", shown.filter),
        .text("record-path", "File in the pane's own record", tab.record.path),
        .text("load-origin", "Load origin", "\(tab.loadOrigin)"),
        .text("sort-origin", "Sort origin", "\(tab.sortOrigin)"),
      ])
  }
}
