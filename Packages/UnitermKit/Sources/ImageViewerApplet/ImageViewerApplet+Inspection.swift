import AppletKit

extension ImageViewerApplet {
  /// The source and position the pane holds. The folder's listing is never published, since its
  /// size is not bounded. Only its position and count are.
  public func inspectionSections() -> [AppletInspectionSection] {
    [
      AppletInspectionSection(
        id: "image-viewer", heading: "Image viewer",
        fields: [
          .text("path", "Stored source", record.path),
          .text("current", "Stored current image", record.current),
          .text("sort", "Stored sort", record.sort.rawValue),
          .number("zoom-level", "Zoom decode level", zoomLevel),
          .text("source-name", "Shown image", sourceName),
          .text("source-real-path", "Shown image's real path", sourceRealPath),
          .text("phase", "Phase", phaseName),
          .number("listing-index", "Position in the listing", listing.index),
          .number("listing-count", "Images listed", listing.count),
          .flag("listing-complete", "Listing complete", listing.isComplete),
          .text("load-origin", "Load origin", "\(loadOrigin)"),
        ])
    ]
  }

  private var phaseName: String {
    switch phase {
    case .empty: return "empty"
    case .opening: return "opening"
    case .showing: return "showing"
    case .problem: return "problem"
    }
  }
}
