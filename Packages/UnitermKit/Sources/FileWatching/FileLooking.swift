/// What a watch of one name reports.
public enum FileNameEvent: Equatable, Sendable {
  case changed

  /// The watch is gone.
  case lost(FileWatchLoss)
}

/// Why a watch that was set up is gone.
public enum FileWatchLoss: Equatable, Sendable {
  /// Its helper crashed. It is safe to watch again at once.
  case crashed

  /// uniterm ended its helper, or its drive is gone. A watch set up at once could stick the next
  /// helper, so it waits for the user.
  case ended

  /// The name's folder could not be held any longer, or no descriptor was left for it.
  case unwatched

  /// Its helpers kept crashing, so it is not set up again unasked.
  case givenUp(String)
}

/// The watch of one name. The crashes counted against a watch are its handle's, so a name keeps its
/// handle for as long as it is watched.
public protocol FileWatchHandle: AnyObject, Sendable {
  /// Ends the watch for good, and returns at once.
  func stop()

  /// The user asked for what is watched, so the crashes so far no longer count against the watch.
  func renew()
}

/// Who waits for a lookup.
public struct FileAsk: Equatable, Sendable {
  /// Nobody looks at what it is for, so it leaves places for what somebody does look at.
  public var isBackground: Bool

  /// The user asked by name, so it does not wait for a helper that is started again.
  public var skipsRestartWait: Bool

  public init(isBackground: Bool = false, skipsRestartWait: Bool = false) {
    self.isBackground = isBackground
    self.skipsRestartWait = skipsRestartWait
  }
}

/// The answer to watching a name.
public enum FileWatchAnswer: Equatable, Sendable {
  /// Every change from now on is reported. It says nothing of what the name holds.
  case watching

  /// A link stands on the way to the name. `at` is the link, which is the beginning of the path.
  case link(at: String, target: String)

  /// The file system's own refusal, such as a folder that is not there.
  case refused(Int32)

  /// It could not be watched now, and may be later.
  case unchecked

  /// It cannot be watched, and asking again would not help.
  case givenUp(String)
}

/// What one name holds, with no link followed.
public enum FileLookAnswer: Equatable, Sendable {
  case found(FileSignature)

  /// The name is a link.
  case link(target: String)

  /// A link stands on the way to the name, as in `FileWatchAnswer`.
  case linkOnTheWay(at: String, target: String)

  case missing

  /// It could not be checked, so nothing may be concluded about the name.
  case unchecked

  /// It cannot be checked, and asking again would not help.
  case givenUp(String)
}

/// How a watcher looks at names and watches them. The app's asks the lookup helpers, so nothing here
/// touches a file system in uniterm. A cancelled task withdraws what it asked for.
public protocol FileLooking: Sendable {
  /// A watch that nothing runs yet. `report` may be called on any thread.
  func makeWatch(
    report: @escaping @Sendable (FileNameEvent) -> Void
  ) -> any FileWatchHandle

  /// Watches one name in its folder, which the name may be missing from. A link at the name is
  /// watched as itself, and no link on the way is followed.
  func watch(_ path: String, on handle: any FileWatchHandle, ask: FileAsk) async -> FileWatchAnswer

  func look(_ path: String, ask: FileAsk) async -> FileLookAnswer
}
