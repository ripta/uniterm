import AppletKit

extension BrowserApplet {
  /// The browser holds nothing of its own beyond its tabs.
  public func inspectionSections() -> [AppletInspectionSection] { [] }

  /// One tab's stored values. It reads no web view, so a background tab restored lazily stays
  /// unbuilt and unloaded after the read.
  public func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] {
    guard let tab = tabs.first(where: { $0.id == tab }) else { return [] }

    let owners: [AppletInspectionField] = [
      .text("owner", "Owning grant", tabOwners[tab.id]?.grant),
      .text("popup-owner", "Grant whose page opened it", popupOwners[tab.id]?.grant),
    ]

    return [
      AppletInspectionSection(
        id: "browser", heading: "Browser", fields: tab.inspectionFields + owners)
    ]
  }
}
