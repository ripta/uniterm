import ControllerPackage
import Foundation
import ScriptWire

/// What triggered a command: the palette, the key a controller bound to it, or a choice in the
/// drop-down of its menu bar icon.
public enum CommandInput: Equatable, Sendable {
  case palette
  case key(ControllerKey)
  case menuBar

  /// The text a script reads, which is `palette`, `menu-bar`, or the key's canonical spelling.
  public var text: String {
    switch self {
    case .palette: return "palette"
    case .key(let key): return key.spelling
    case .menuBar: return "menu-bar"
    }
  }
}

/// One invocation the user made, as the controller reads it.
public struct CommandEvent: Equatable, Sendable {
  /// The event's place in its run, counted from 1.
  public let sequence: UInt64

  /// The command's name, as the controller declared it.
  public let name: String

  /// The identity of the member pane whose content had focus. A choice in the menu bar comes from
  /// no pane, so it has none.
  public let pane: String?

  public let input: String

  /// The identity of the window the command was invoked in. A choice in the menu bar has none.
  public let window: String?

  /// The value of the group or list entry the user chose, exactly as the script set it. Nil for a
  /// command that came with no entry.
  public let value: String?
}

/// The commands one run declared and the events their invocations made.
///
/// A cursor names a place in one run. Its high bits are the run's epoch, which no other run of the
/// host shares, and its low bits count the events. A cursor from another run is refused by its
/// epoch, so it never reads as a position in this one.
struct RunCommands {
  /// The most events a run keeps. A full buffer drops its oldest.
  static let bufferLimit = 256

  /// The most events one reply carries. The rest wait for the next read, and the cursor moves only
  /// past what was read.
  static let eventsPerReply = 64

  let epoch: UInt64

  /// The commands the palette and the keys may invoke.
  let paletteCommands: [DeclaredCommand]

  /// The commands a drop-down element may name. They never reach the palette or the keys.
  let menuBarCommands: [DeclaredCommand]

  /// The events recorded so far, counting those the buffer dropped.
  private(set) var recorded: UInt64 = 0
  private(set) var events: [CommandEvent] = []

  /// The keys whose drop the user has been told of in this run. A re-registered run starts afresh.
  private var reportedDrops: Set<ControllerKey> = []

  init(epoch: UInt64, paletteCommands: [DeclaredCommand], menuBarCommands: [DeclaredCommand] = []) {
    self.epoch = epoch
    self.paletteCommands = paletteCommands
    self.menuBarCommands = menuBarCommands
  }

  /// The names the run declared in either place, each once, palette names first.
  var names: [String] {
    var seen = Set<String>()

    return (paletteCommands + menuBarCommands).map(\.name).filter { seen.insert($0).inserted }
  }

  /// The cursor for a count of events.
  func cursor(_ count: UInt64) -> UInt64 { epoch << 32 | count }

  /// Marks the key's drop as told. True the first time only.
  mutating func noteDrop(of key: ControllerKey) -> Bool {
    reportedDrops.insert(key).inserted
  }

  var newestCursor: UInt64 { cursor(recorded) }

  mutating func append(
    name: String, pane: String?, input: String, window: String?, value: String? = nil
  ) {
    guard recorded < UInt64(UInt32.max) else { return }

    recorded += 1
    events.append(
      CommandEvent(
        sequence: recorded, name: name, pane: pane, input: input, window: window, value: value))

    if events.count > Self.bufferLimit { events.removeFirst(events.count - Self.bufferLimit) }
  }

  /// The count a cursor holds, or why it is not one of this run's.
  func position(of cursor: UInt64) -> Result<UInt64, ScriptCallError> {
    guard cursor >> 32 == epoch else {
      return .failure(
        .badArgument("the cursor is from before this run, so it names no position in it"))
    }

    let count = cursor & 0xFFFF_FFFF

    guard count <= recorded else {
      return .failure(
        .badArgument("the cursor is past the newest event, which is at \(newestCursor)"))
    }

    return .success(count)
  }

  func hasNews(after count: UInt64) -> Bool { count < recorded }

  /// What a read after `count` finds: the events the buffer still holds, how many it dropped
  /// before them, and the count to read from next.
  func read(after count: UInt64) -> (events: [CommandEvent], dropped: UInt64, next: UInt64) {
    let oldest = recorded - UInt64(events.count) + 1
    let dropped = oldest > count + 1 ? oldest - count - 1 : 0
    let taken = events.filter { $0.sequence > count }.prefix(Self.eventsPerReply)

    return (Array(taken), dropped, taken.last?.sequence ?? count)
  }
}

/// A read that waits for an event or for its timeout.
struct PendingCommandRead {
  let id: UInt32
  let epoch: UInt64
  let count: UInt64
  let serial: UInt64
  var cancelTimer: () -> Void
}

extension ScriptHost {
  static let commandsEndedText =
    "The run ended, was revoked, or lost its window, so its commands and events are gone."

  static let commandPowerEndedText =
    "This program no longer holds the power to declare commands, so it gets no events."

  // MARK: Registering

  /// Makes an admitted run's declared commands live. A run that holds no command-declaring power
  /// registers nothing, so no command exists for it.
  func registerCommands(for run: ControllerRun) {
    guard CommandDeclarers.current.holdsPower(run.standing),
      CommandDeclarers.current.holdsPower(run.scopes)
    else { return }

    endCommands(of: run.connection)

    guard lastCommandEpoch < Self.maxCommandEpoch else { return }

    lastCommandEpoch += 1

    commandRuns[run.connection] = RunCommands(
      epoch: lastCommandEpoch,
      paletteCommands: CommandDeclarers.current.declaredCommands(run.standing, in: .palette),
      menuBarCommands: CommandDeclarers.current.declaredCommands(run.standing, in: .menuBar))
  }

  /// Removes a run's commands and fails each read that waits, as ended. It runs from the one path
  /// every end of authority takes, so a revoked run, a closed connection, a replaced peer, a closed
  /// window, and an ended source session all end the commands together. It may run more than once.
  func endCommands(of id: UInt64) {
    guard commandRuns.removeValue(forKey: id) != nil else { return }

    let reads = commandReads.removeValue(forKey: id) ?? []
    let connection = listener.findConnection(id)

    for read in reads {
      read.cancelTimer()
      connection?.reply(id: read.id, result: .failure(.ended, Self.commandsEndedText))
    }
  }

  // MARK: Asking

  /// The palette commands a live run declared, in the order it declared them. A run that ended, or
  /// that lost the power, has none. The commands a drop-down holds are not here, so they reach
  /// neither the palette nor the keys.
  public func controllerCommands(of connection: UInt64) -> [DeclaredCommand] {
    guard let run = liveRun(connection), commandRuns[connection] != nil,
      CommandDeclarers.current.holdsPower(run.standing)
    else { return [] }

    return commandRuns[connection]?.paletteCommands ?? []
  }

  /// Records that the user invoked a command of a live run, in the window `window` names. Nothing
  /// is recorded, and false comes back, when the run ended, lost the power, or never declared the
  /// command. A read that waits is answered. Recording never waits on the controller.
  ///
  /// The window is required, so a caller cannot leave out the one place the event came from.
  @discardableResult
  public func recordCommandEvent(
    connection id: UInt64, command: String, pane: String, window: String, input: CommandInput
  ) -> Bool {
    guard let run = liveRun(id), CommandDeclarers.current.holdsPower(run.standing),
      var commands = commandRuns[id],
      commands.paletteCommands.contains(where: { $0.name == command })
    else { return false }

    commands.append(name: command, pane: pane, input: input.text, window: window)
    commandRuns[id] = commands

    serveCommandReads(of: id)

    return true
  }

  /// True while the run's process is stopped, by the same observed state the palette reads.
  func isStopped(_ id: UInt64) -> Bool {
    switch controllerProcessState(id) {
    case .other(let stopped): return stopped
    case .spawned(let state): return state.isSuspended
    }
  }

  /// The most bytes of an entry's value. A longer value is refused where the layout is set, and
  /// never cut.
  static let maxMenuBarValueBytes = MenuBarLayout.maxValueBytes

  /// Records that the user chose a drop-down element of a live run. Nothing is recorded, and false
  /// comes back, when the run ended, lost the power, never declared the command under `:menu-bar`,
  /// or is stopped. A stopped run's drop-down shows none of its elements, so a stale click on one
  /// is dropped. The event has no pane and no window. `value` is the chosen entry's value, or nil
  /// for an action.
  @discardableResult
  public func recordMenuBarEvent(connection id: UInt64, command: String, value: String?) -> Bool {
    guard let run = liveRun(id), CommandDeclarers.current.holdsPower(run.standing),
      var commands = commandRuns[id],
      commands.menuBarCommands.contains(where: { $0.name == command }),
      value.map({ $0.utf8.count <= Self.maxMenuBarValueBytes }) ?? true
    else { return false }

    guard !isStopped(id) else { return false }

    commands.append(
      name: command, pane: nil, input: CommandInput.menuBar.text, window: nil, value: value)
    commandRuns[id] = commands

    serveCommandReads(of: id)

    return true
  }

  /// Whether this is the first time in the run that a press of the key lost to another owner. A run
  /// that is gone returns false, so nothing is told for it.
  public func noteDroppedKey(connection id: UInt64, key: ControllerKey) -> Bool {
    guard var commands = commandRuns[id] else { return false }

    let first = commands.noteDrop(of: key)
    commandRuns[id] = commands

    return first
  }

  // MARK: Reading

  /// The refusal for a read whose caller no longer holds the power, or nil. It asks again at the
  /// moment a read completes, so a program whose run changed or whose power went gets no event.
  func commandReadRefusal(on connection: ScriptConnection) -> ScriptResult? {
    if let refusal = authorize(connection) { return refusal }

    guard let run = liveRun(connection.id), commandRuns[connection.id] != nil else {
      return .failure(.ended, Self.commandsEndedText)
    }

    guard CommandDeclarers.current.holdsPower(run.standing) else {
      return .failure(.ended, Self.commandPowerEndedText)
    }

    return nil
  }

  /// Runs `read-command-events`. The power has passed. A read with no cursor answers at once with
  /// the newest cursor. A read with a cursor answers at once when an event waits, or when its
  /// timeout is 0, and otherwise waits.
  func readCommandEvents(
    cursor: UInt64?, timeoutMilliseconds: UInt32, id: UInt32, on connection: ScriptConnection
  ) {
    if let refusal = commandReadRefusal(on: connection) {
      return connection.reply(id: id, result: refusal)
    }

    guard let commands = commandRuns[connection.id] else {
      return connection.reply(id: id, result: .failure(.ended, Self.commandsEndedText))
    }

    guard let cursor else {
      return connection.reply(
        id: id,
        result: Self.commandReply(
          events: [], cursor: commands.newestCursor, dropped: 0, commands: commands))
    }

    let count: UInt64

    switch commands.position(of: cursor) {
    case .failure(let error):
      return connection.reply(id: id, result: .failure(error.kind, error.text))

    case .success(let position):
      count = position
    }

    if commands.hasNews(after: count) || timeoutMilliseconds == 0 {
      return connection.reply(id: id, result: Self.answer(commands, after: count))
    }

    lastCommandReadSerial += 1

    let serial = lastCommandReadSerial
    let cancel = commandTimer(Double(timeoutMilliseconds) / 1000) { [weak self] in
      self?.commandReadTimedOut(connection: connection.id, serial: serial)
    }

    commandReads[connection.id, default: []].append(
      PendingCommandRead(
        id: id, epoch: commands.epoch, count: count, serial: serial, cancelTimer: cancel))
  }

  /// Fails each read of the connection that waits, as ended, then answers the cancel. A script that
  /// an interrupt cut out of a read sends it, so the abandoned read frees its in-flight slot at
  /// once and the connection's next call is read.
  func cancelCommandReads(id: UInt32, on connection: ScriptConnection) {
    for read in commandReads.removeValue(forKey: connection.id) ?? [] {
      read.cancelTimer()
      connection.reply(id: read.id, result: .failure(.ended, Self.commandReadCancelledText))
    }

    connection.reply(id: id, result: .ok(Data()))
  }

  static let commandReadCancelledText = "The script stopped waiting for command events."

  static func answer(_ commands: RunCommands, after count: UInt64) -> ScriptResult {
    let read = commands.read(after: count)

    return commandReply(
      events: read.events, cursor: commands.cursor(read.next), dropped: read.dropped,
      commands: commands)
  }

  /// The reply of a read: the events, the cursor to read from next, how many events the buffer
  /// dropped before them, and the names of the commands the run declared.
  static func commandReply(
    events: [CommandEvent], cursor: UInt64, dropped: UInt64, commands: RunCommands
  ) -> ScriptResult {
    let value = ScriptValue.record([
      "events": .array(
        events.map {
          var fields: [String: ScriptValue] = [
            "name": .string($0.name), "input": .string($0.input),
          ]

          if let pane = $0.pane { fields["pane"] = .string(pane) }

          if let window = $0.window { fields["window"] = .string(window) }

          if let value = $0.value { fields["value"] = .string(value) }

          return .record(fields)
        }),
      "cursor": .integer(cursor),
      "dropped": .integer(dropped),
      "commands": .array(commands.names.map { .string($0) }),
    ])

    return result(of: value)
  }

  /// Answers each waiting read of a run that now has an event. Each is checked again first.
  private func serveCommandReads(of id: UInt64) {
    guard let reads = commandReads[id], let commands = commandRuns[id],
      let connection = listener.findConnection(id)
    else { return }

    var waiting: [PendingCommandRead] = []

    for read in reads {
      guard read.epoch == commands.epoch, commands.hasNews(after: read.count) else {
        waiting.append(read)

        continue
      }

      read.cancelTimer()
      completeCommandRead(read, on: connection, commands: commands)
    }

    commandReads[id] = waiting.isEmpty ? nil : waiting
  }

  private func commandReadTimedOut(connection id: UInt64, serial: UInt64) {
    guard let read = commandReads[id]?.first(where: { $0.serial == serial }),
      let connection = listener.findConnection(id)
    else { return }

    commandReads[id]?.removeAll { $0.serial == serial }

    if commandReads[id]?.isEmpty == true { commandReads[id] = nil }

    guard let commands = commandRuns[id], commands.epoch == read.epoch else {
      return connection.reply(id: read.id, result: .failure(.ended, Self.commandsEndedText))
    }

    completeCommandRead(read, on: connection, commands: commands)
  }

  private func completeCommandRead(
    _ read: PendingCommandRead, on connection: ScriptConnection, commands: RunCommands
  ) {
    if let refusal = commandReadRefusal(on: connection) {
      return connection.reply(id: read.id, result: refusal)
    }

    connection.reply(id: read.id, result: Self.answer(commands, after: read.count))
  }

  /// The most runs of commands one host numbers. A cursor holds the epoch in 21 bits.
  static let maxCommandEpoch: UInt64 = (1 << 21) - 1

  /// How a read's timeout is timed. Only a test replaces it.
  nonisolated static func liveCommandTimer(
    _ seconds: Double, _ fire: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))

      guard !Task.isCancelled else { return }

      fire()
    }

    return { task.cancel() }
  }
}
