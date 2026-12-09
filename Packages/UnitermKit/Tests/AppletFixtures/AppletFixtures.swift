import AppletKit

// The fixtures build only in debug, so a release app that links this target carries none of
// their code. The app's registration is compiled out of release builds too.
#if DEBUG
  /// The hosted fixture applets, as the tests and a debug build register them. A release build never
  /// registers them, so no shipped applet gains exec support through them.
  public enum AppletFixtures {
    /// Each fixture supports both access modes, with and without an exec driver.
    public static let declarations: [AppletTypeDeclaration] = [
      AppletTypeDeclaration(
        typeID: SlidesFixture.typeID, displayName: "Slides fixture",
        symbolName: "rectangle.on.rectangle",
        opens: [], controlSupport: ControlCombination.all),
      AppletTypeDeclaration(
        typeID: NotesFixture.typeID, displayName: "Notes fixture", symbolName: "note.text",
        opens: [], controlSupport: ControlCombination.all),
      AppletTypeDeclaration(
        typeID: ChartFixture.typeID, displayName: "Chart fixture", symbolName: "chart.xyaxis.line",
        opens: [], controlSupport: ControlCombination.all),
      AppletTypeDeclaration(
        typeID: PathsFixture.typeID, displayName: "Paths fixture", symbolName: "doc.text",
        opens: [], controlSupport: ControlCombination.all),
      AppletTypeDeclaration(
        typeID: PoweredFixture.typeID, displayName: "Powered fixture", symbolName: "bolt",
        opens: [], controlSupport: ControlCombination.all),
      AppletTypeDeclaration(
        typeID: MarkedFixture.typeID, displayName: "Marked fixture", symbolName: "gearshape.2",
        opens: [], controlSupport: ControlCombination.all),
      AppletTypeDeclaration(
        typeID: TabbedViewerFixture.typeID, displayName: "Tabbed viewer fixture",
        symbolName: "square.stack", opens: [], controlSupport: ControlCombination.all),
    ]

    public static let typeIDs: Set<String> = Set(declarations.map(\.typeID))

    /// A fresh fixture of the type, or nil for a type that is not a fixture.
    @MainActor
    public static func make(typeID: String) -> (any Applet)? {
      switch typeID {
      case SlidesFixture.typeID: return SlidesFixture()
      case NotesFixture.typeID: return NotesFixture()
      case ChartFixture.typeID: return ChartFixture()
      case PathsFixture.typeID: return PathsFixture()
      case PoweredFixture.typeID: return PoweredFixture()
      case MarkedFixture.typeID: return MarkedFixture()
      case TabbedViewerFixture.typeID: return TabbedViewerFixture()
      case CaptureFixture.typeID: return CaptureFixture()
      default: return nil
      }
    }

    /// The restore pair of each fixture, as the debug app registers them. The two fixtures with no
    /// saved state check the type and build a fresh one.
    public static var restorations: [AppletRestoration] {
      [
        AppletRestoration(
          typeID: SlidesFixture.typeID, step: { try SlidesFixture.restoreValue($0) },
          build: { SlidesFixture(restored: $0) }),
        AppletRestoration(
          typeID: NotesFixture.typeID, step: { try NotesFixture.restoreValue($0) },
          build: { NotesFixture(restored: $0) }),
        AppletRestoration(
          typeID: ChartFixture.typeID, step: { try ChartFixture.restoreValue($0) },
          build: { ChartFixture(restored: $0) }),
        AppletRestoration(
          typeID: PathsFixture.typeID, step: { _ in () }, build: { _ in PathsFixture() }),
        AppletRestoration(
          typeID: PoweredFixture.typeID, step: { _ in () }, build: { _ in PoweredFixture() }),
        AppletRestoration(
          typeID: MarkedFixture.typeID, step: { try MarkedFixture.restoreValue($0) },
          build: { MarkedFixture(tabs: $0) }),
        AppletRestoration(
          typeID: TabbedViewerFixture.typeID, step: { _ in () },
          build: { _ in TabbedViewerFixture() }),
      ]
    }

    /// Restores a fixture from its description. It throws for a type that is not a fixture.
    @MainActor
    public static func restore(_ description: AppletDescription) throws -> any Applet {
      switch description.type {
      case SlidesFixture.typeID: return try SlidesFixture(restoring: description)
      case NotesFixture.typeID: return try NotesFixture(restoring: description)
      case ChartFixture.typeID: return try ChartFixture(restoring: description)
      case PathsFixture.typeID: return PathsFixture()
      case PoweredFixture.typeID: return PoweredFixture()
      case MarkedFixture.typeID: return try MarkedFixture(restoring: description)
      case TabbedViewerFixture.typeID: return TabbedViewerFixture()
      default:
        throw AppletRestoreError.unsupported("the applet type \"\(description.type)\" is unknown")
      }
    }
  }
#endif
