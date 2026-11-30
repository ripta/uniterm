import AppKit
import AppletKit

#if DEBUG
  /// A pane with one command that needs a capability the caller of the fixture names. A test uses
  /// it to prove how shared dispatch answers a command whose capability this build lacks, without
  /// a real feature behind the name.
  @MainActor
  public final class CapabilityStandInFixture: FixtureApplet, AppletCommandHandling {
    public nonisolated static let typeID = "fixture-capability-stand-in"

    public let capabilities: AppletCapabilitySet
    public let commandSchema: AppletCommandSchema

    /// How many commands reached the applet. A refused command never counts.
    public private(set) var performed = 0

    public init(needing capability: String, listing capabilities: AppletCapabilitySet) {
      self.capabilities = capabilities
      commandSchema = AppletCommandSchema(
        appletType: Self.typeID, version: AppletSchemaVersion(0, 0),
        commands: [
          AppletMessageSchema(
            name: "use", summary: "Needs a capability the pane may not list.",
            capability: capability)
        ], events: [])

      super.init(typeID: Self.typeID, title: "Capability stand-in", buttonTitle: "Use")
    }

    public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
      -> AppletCommandReply
    {
      performed += 1

      return .immediate(.object([:]))
    }
  }
#endif
