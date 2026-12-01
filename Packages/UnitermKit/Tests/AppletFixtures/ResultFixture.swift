import AppKit
import AppletKit

#if DEBUG
  /// A pane that keeps results under handles, as the browser does, with no page behind them. A
  /// test makes a result of a stated size, finishes it now or later, and reads it back in chunks.
  /// It proves the shared store, the byte carrier, and the exec read hold against an applet that
  /// needs no web view.
  @MainActor
  public final class ResultFixture: FixtureApplet, AppletCommandHandling {
    public nonisolated static let typeID = "fixture-results"

    public nonisolated static let schema = AppletCommandSchema(
      appletType: typeID, version: AppletSchemaVersion(0, 0),
      commands: [
        AppletMessageSchema(
          name: "make-result",
          summary: "Keeps a result of the given size under a new handle, and answers with it.",
          arguments: AppletObjectSchema([
            "size": .init(.integer(minimum: 0, maximum: 64 * 1024 * 1024)),
            "later": .init(.boolean, required: false),
          ])),
        AppletMessageSchema(
          name: "finish-result", summary: "Finishes a result made with later.",
          arguments: AppletObjectSchema([
            "handle": .init(.string(maxBytes: 32)),
            "size": .init(.integer(minimum: 0, maximum: 1 << 26)),
          ])),
        AppletMessageSchema(
          name: "read-result", summary: "Reads one chunk of a result.",
          arguments: AppletObjectSchema([
            "handle": .init(.string(maxBytes: 32)),
            "offset": .init(.integer(minimum: 0, maximum: 1 << 40)),
          ])),
        AppletMessageSchema(
          name: "discard-result", summary: "Frees a result.",
          arguments: AppletObjectSchema(["handle": .init(.string(maxBytes: 32))])),
      ],
      events: [])

    public let results: ResultStore

    public init(limits: ResultLimits = .live) {
      results = ResultStore(limits: limits)

      super.init(typeID: Self.typeID, title: "Result fixture", buttonTitle: "Go")
    }

    public var commandSchema: AppletCommandSchema { Self.schema }

    /// The byte at a position of a result. A reader checks a joined result against it.
    public nonisolated static func byte(at position: Int) -> UInt8 {
      UInt8(truncatingIfNeeded: position % 251)
    }

    private func content(size: Int) -> Data {
      Data((0..<size).map { Self.byte(at: $0) })
    }

    public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
      -> AppletCommandReply
    {
      let owner = command.caller ?? AppletCaller(grant: "none")
      let tab = publishedTabs.first.id

      func text(_ name: String) throws(AppletCommandError) -> String {
        guard case .string(let value)? = command.arguments[name] else {
          throw AppletCommandError(.badArgument, "\(name) is missing")
        }

        return value
      }

      func number(_ name: String) -> Int {
        if case .number(let value)? = command.arguments[name] { return Int(value) }

        return 0
      }

      switch command.name {
      case "make-result":
        let handle = try results.reserve(owner: owner, tab: tab, kind: command.callerKind)

        if command.arguments["later"] != .bool(true) {
          results.complete(handle, with: content(size: number("size")))
        }

        return .immediate(.object(["handle": .string(handle)]))

      case "finish-result":
        results.complete(try text("handle"), with: content(size: number("size")))

        return .immediate(.object([:]))

      case "read-result":
        switch try results.read(
          try text("handle"), by: command.caller, kind: command.callerKind,
          offset: number("offset"))
        {
        case .pending: return .immediate(.object(["pending": .bool(true)]))
        case .failed(let error): return .immediate(.object(["error": error]))

        case .chunk(let data, let offset):
          return .immediateWithBytes(
            AppletReply(.object(["offset": .number(Double(offset))]), bytes: ["data": data]))
        }

      case "discard-result":
        try results.discard(try text("handle"), by: command.caller)

        return .immediate(.object([:]))

      default:
        throw AppletCommandError(.unknownCommand, "no such command")
      }
    }
  }
#endif
