import AppKit
import AppletKit
import StatusKit

#if DEBUG
  /// A pane whose commands need a power beyond control of the pane, as the browser's do. It keeps
  /// the caller and the tab each command carried, so a test sees what the host handed it.
  @MainActor
  public final class PoweredFixture: FixtureApplet, AppletCommandHandling {
    public nonisolated static let typeID = "fixture-powered"

    public nonisolated static let schema = AppletCommandSchema(
      appletType: typeID, version: AppletSchemaVersion(0, 0),
      commands: [
        AppletMessageSchema(
          name: "go", summary: "Needs browser navigation and answers with the tab.",
          requires: .browserNavigation),
        AppletMessageSchema(
          name: "look", summary: "Needs browser read and answers with the tab.",
          requires: .browserRead),
        AppletMessageSchema(
          name: "either", summary: "Needs browser read or browser script.",
          requires: .browserRead, orAny: [.browserScript]),
        AppletMessageSchema(name: "free", summary: "Needs no power beyond control."),
        AppletMessageSchema(
          name: "script", summary: "Needs browser script.", requires: .browserScript),
        AppletMessageSchema(
          name: "input", summary: "Needs browser input.", requires: .browserInput),
        AppletMessageSchema(
          name: "cookies", summary: "Needs browser cookies.", requires: .browserCookies),
        AppletMessageSchema(
          name: "capture", summary: "Needs pane capture.", requires: .paneCapture),
        AppletMessageSchema(
          name: "network", summary: "Needs browser network read.", requires: .browserNetworkRead),
        AppletMessageSchema(
          name: "emulation", summary: "Needs browser emulation.", requires: .browserEmulation),
        AppletMessageSchema(
          name: "console", summary: "Needs browser console.", requires: .browserConsole),
        AppletMessageSchema(
          name: "netcontrol", summary: "Needs browser network control.",
          requires: .browserNetworkControl),
        AppletMessageSchema(
          name: "debug", summary: "Needs browser debug.", requires: .browserDebug),
        AppletMessageSchema(
          name: "raw", summary: "Needs browser inspector raw.", requires: .browserInspectorRaw),
        AppletMessageSchema(
          name: "gated", summary: "Needs a capability the applet may not list.",
          capability: gatedCapability),
        AppletMessageSchema(
          name: "gated-powered", summary: "Needs browser script and a capability.",
          requires: .browserScript, capability: gatedCapability),
        AppletMessageSchema(
          name: "gated-fails", summary: "Needs a listed capability and fails when it runs.",
          capability: gatedCapability),
        AppletMessageSchema(
          name: "grab", summary: "Takes the keyboard through the host's gate.", takes: .keyboard),
        AppletMessageSchema(
          name: "fail", summary: "Refuses with the code it is given.",
          arguments: AppletObjectSchema([
            "code": .init(.choice(AppletCommandError.Code.allCases.map(\.rawValue)))
          ]),
          example: .object(["code": .string("refused")])),
      ],
      events: [])

    /// The capability two of the commands need.
    public nonisolated static let gatedCapability = "fixture/gated"

    /// The capabilities this pane lists. A test turns one off by building the pane without it.
    public let capabilities: AppletCapabilitySet

    /// How many commands reached the applet. A refused command never counts.
    public private(set) var performed = 0

    /// How many `grab` commands took a turn of the keyboard budget.
    public private(set) var grabbed = 0

    /// The caller and tab the last command carried.
    public private(set) var lastCaller: AppletCaller?
    public private(set) var lastTab: AppletTabID?

    public init(capabilities: AppletCapabilitySet = AppletCapabilitySet([gatedCapability])) {
      self.capabilities = capabilities

      super.init(typeID: Self.typeID, title: "Powered fixture", buttonTitle: "Go")
    }

    public var commandSchema: AppletCommandSchema { Self.schema }

    public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
      -> AppletCommandReply
    {
      performed += 1
      lastCaller = command.caller
      lastTab = command.tab

      if command.name == "fail", case .string(let raw)? = command.arguments["code"],
        let code = AppletCommandError.Code(rawValue: raw)
      {
        throw AppletCommandError(code, "the fixture refused with \(raw)")
      }

      if command.name == "grab" {
        let moved = try host?.applet(self, take: .keyboard, for: command.budget) { true }

        guard moved == true else { throw AppletCommandError(.failed, "the fixture had no host") }

        grabbed += 1
      }

      if command.name == "gated-fails" {
        throw AppletCommandError(.failed, "the listed capability could not run now")
      }

      return .immediate(.object([:]))
    }
  }
#endif
