import AppKit
import AppletKit

#if DEBUG
  /// An applet with one command that is delivered once per turn and one that is not, and a retired
  /// command name. It records the order commands arrive in.
  @MainActor
  public final class CostlyFixture: FixtureApplet, AppletCommandHandling {
    public nonisolated static let typeID = "fixture-costly"

    public nonisolated static let schema = AppletCommandSchema(
      appletType: typeID, version: AppletSchemaVersion(0, 0),
      commands: [
        AppletMessageSchema(
          name: "heavy", summary: "A command whose effect is costly.",
          arguments: AppletObjectSchema(["tag": .init(.string(maxBytes: 16))]),
          example: .object(["tag": .string("a")]), onePerTurn: true),
        AppletMessageSchema(
          name: "light", summary: "A command that costs little.",
          arguments: AppletObjectSchema(["tag": .init(.string(maxBytes: 16))]),
          example: .object(["tag": .string("a")])),
      ],
      events: [],
      retired: [AppletRetiredCommand(name: "old", replacement: "heavy, which does the work")])

    public private(set) var arrived: [String] = []

    public init() {
      super.init(typeID: Self.typeID, title: "Costly fixture", buttonTitle: "Go")
    }

    public var commandSchema: AppletCommandSchema { Self.schema }

    public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
      -> AppletCommandReply
    {
      guard case .string(let tag)? = command.arguments["tag"] else {
        throw AppletCommandError(.badArgument, "the tag is missing")
      }

      arrived.append("\(command.name):\(tag)")

      return .immediate(.object(["tag": .string(tag)]))
    }

    override var payload: JSONValue { .object([:]) }
  }
#endif
