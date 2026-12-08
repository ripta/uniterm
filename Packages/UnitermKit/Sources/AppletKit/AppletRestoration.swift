import Foundation

/// Counts the typed decodes that run on the main thread, so a test proves a launch moved them off
/// it. A decode that is part of an applet's restore step, `decoded(as:)`, and the layout codec each
/// count. Release builds count nothing.
///
/// Counting is a convention. The three entry points call `record`. A build that made its own
/// `JSONDecoder` on the main thread would not be counted.
package enum MainThreadDecodeProbe {
  #if DEBUG
    private static let state = NSLock()
    nonisolated(unsafe) private static var counted = 0

    /// How many decodes ran on the main thread since the last `reset`.
    package static var count: Int {
      state.lock()
      defer { state.unlock() }

      return counted
    }

    package static func reset() {
      state.lock()
      counted = 0
      state.unlock()
    }
  #endif

  package static func record() {
    #if DEBUG
      guard Thread.isMainThread else { return }

      state.lock()
      counted += 1
      state.unlock()
    #endif
  }
}

/// An applet that is ready to be built on the main thread, or the reason it cannot be.
///
/// Everything slow happened already, off the main thread, when the restorers prepared it. What is
/// left is the main-thread build from a typed value. A description whose step or build throws
/// reaches its host as itself, so the host can keep its exact bytes in a placeholder.
public struct PreparedApplet: Sendable {
  /// The description the applet was prepared from.
  public let description: AppletDescription

  private let outcome: Result<MainBuild, any Error>

  init(description: AppletDescription, outcome: Result<MainBuild, any Error>) {
    self.description = description
    self.outcome = outcome
  }

  /// Builds the applet. It throws what the step threw, or what the build throws.
  @MainActor
  public func build() throws -> any Applet {
    try outcome.get().run()
  }

  /// A main-thread build that has captured its typed value.
  ///
  /// The closure is main-actor isolated, so the compiler lets only the main actor call it. It may
  /// capture main-actor services that are not `Sendable`. Nothing else reads those captures.
  struct MainBuild: Sendable {
    let call: @MainActor () throws -> any Applet

    @MainActor
    func run() throws -> any Applet { try call() }
  }
}

/// One applet type's restore, as a pair that cannot be registered in halves.
///
/// The step is synchronous and nonisolated, so it runs off the main thread and cannot await the
/// main actor. It turns a description into a typed `Sendable` value. The build is main-actor
/// isolated and turns that value into an applet. The step must not hop to the main thread, and it
/// must have no effect a discarded launch would regret, since a quit throws its value away.
///
/// The description a step reads may carry an undo-only part, such as closed tabs. The step turns
/// that part into its typed value too, so a reopen after a close decodes nothing on the main
/// thread. A part that cannot be read costs the pane only that part. A payload that cannot be read
/// fails the step.
public struct AppletRestoration: Sendable {
  public let typeID: String

  let prepare: @Sendable (AppletDescription) -> PreparedApplet

  public init<Value: Sendable>(
    typeID: String,
    step: @escaping @Sendable (AppletDescription) throws -> Value,
    build: @escaping @MainActor (Value) throws -> any Applet
  ) {
    self.typeID = typeID

    let builder = ValueBuild(call: build)

    prepare = { description in
      MainThreadDecodeProbe.record()

      do {
        let value = try step(description)

        return PreparedApplet(
          description: description,
          outcome: .success(PreparedApplet.MainBuild(call: { try builder.call(value) })))
      } catch {
        return PreparedApplet(description: description, outcome: .failure(error))
      }
    }
  }

  private struct ValueBuild<Value: Sendable>: Sendable {
    let call: @MainActor (Value) throws -> any Applet
  }
}

/// Every applet type's restore, by type ID.
///
/// Preparing never throws. A type with no registration, and a step that throws, both give a
/// prepared applet that fails when built.
public struct AppletRestorers: Sendable {
  private let pairs: [String: AppletRestoration]
  private let fallback: AppletRestoration?

  /// A duplicate type ID is a programming error and stops the app at once.
  public init(_ pairs: [AppletRestoration]) {
    self.init(pairs: pairs, fallback: nil)
  }

  private init(pairs: [AppletRestoration], fallback: AppletRestoration?) {
    var byType: [String: AppletRestoration] = [:]

    for pair in pairs {
      precondition(byType[pair.typeID] == nil, "two restorers for \(pair.typeID)")
      byType[pair.typeID] = pair
    }

    self.pairs = byType
    self.fallback = fallback
  }

  /// These restorers and one more.
  public func adding(_ pair: AppletRestoration) -> AppletRestorers {
    AppletRestorers(pairs: Array(pairs.values) + [pair], fallback: fallback)
  }

  /// Restorers for tests whose applets ignore the description's type. A type with no registration
  /// of its own goes to `build`, with the description as its value.
  package static func testing(
    _ pairs: [AppletRestoration] = [],
    build: @escaping @MainActor (AppletDescription) throws -> any Applet
  ) -> AppletRestorers {
    AppletRestorers(
      pairs: pairs,
      fallback: AppletRestoration(typeID: "", step: { $0 }, build: build))
  }

  /// Prepares one description. It runs the type's step on the calling thread.
  public func prepare(_ description: AppletDescription) -> PreparedApplet {
    guard let pair = pairs[description.type] ?? fallback else {
      return PreparedApplet(
        description: description,
        outcome: .failure(
          AppletRestoreError.unsupported("the applet type \"\(description.type)\" is unknown")))
    }

    return pair.prepare(description)
  }
}
