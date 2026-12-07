import AppletKit

extension DataViewerApplet {
  /// The file and the view of it the pane shows, as the pane stores them. A pane that shows another
  /// document aside also reports the one its own record holds.
  public func inspectionSections() -> [AppletInspectionSection] {
    let shown = displayed

    return [
      AppletInspectionSection(
        id: "data-viewer", heading: "Data viewer",
        fields: [
          .text("path", "File", shown.path),
          .text("sheet", "Sheet", shown.sheet),
          .encoded("sort", "Sort", shown.sort),
          .text("filter", "Filter", shown.filter),
          .text("record-path", "File in the pane's own record", record.path),
          .text("load-origin", "Load origin", "\(loadOrigin)"),
          .text("sort-origin", "Sort origin", "\(sortOrigin)"),
        ])
    ]
  }
}
