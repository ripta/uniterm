import AppletKit

extension CanvasApplet {
  /// The canvas opens no file. Programs draw on it, so it supports remote control and an exec
  /// driver, with every combination.
  public nonisolated static let typeDeclaration = AppletTypeDeclaration(
    typeID: CanvasSchema.typeID, displayName: "Canvas", symbolName: "scribble", opens: [],
    controlSupport: ControlCombination.all)

  /// The canvas's own commands. Clear Canvas and Export as SVG sit in the Canvas menu and the
  /// palette. The view commands take the keys the map and the terminal use for zoom, since each
  /// applet's keys apply only while its pane has focus. They give the keyboard the pan and zoom a
  /// drag and the wheel give the pointer. The arrow keys pan.
  public static let commandSet = AppletCommandSet(
    typeID: CanvasSchema.typeID, menuTitle: "Canvas",
    commands: [
      AppletCommand(
        name: "clear-canvas", title: "Clear Canvas", home: .applet, section: 0,
        isAvailable: { ($0 as? CanvasApplet)?.canClear ?? false },
        run: { ($0 as? CanvasApplet)?.clearCanvas() }),
      AppletCommand(
        name: "export-svg", title: "Export as SVG\u{2026}", home: .applet, section: 1,
        isAvailable: { ($0 as? CanvasApplet)?.canExport ?? false },
        run: { applet in
          guard let canvas = applet as? CanvasApplet else { return }

          Task { await canvas.exportSVG() }
        }),
      .view(name: "zoom-in", title: "Zoom In", key: KeyChord("+")) { $0.zoomIn() },
      .view(name: "zoom-out", title: "Zoom Out", key: KeyChord("-")) { $0.zoomOut() },
      .view(name: "zoom-to-fit", title: "Zoom to Fit", key: KeyChord("0")) { $0.fitToPane() },
    ])
}

extension AppletCommand {
  /// A View menu command on the canvas's view. It is off while the pane is not a canvas.
  fileprivate static func view(
    name: String, title: String, key: KeyChord, run: @escaping @MainActor (CanvasApplet) -> Void
  ) -> AppletCommand {
    AppletCommand(
      name: name, title: title, key: key, home: .view, section: 3,
      isAvailable: { $0 is CanvasApplet },
      run: { applet in
        guard let canvas = applet as? CanvasApplet else { return }

        run(canvas)
      })
  }
}
