import Foundation
import OSLog

/// This process's own log entries from uniterm's subsystem.
///
/// Only a `*LogStoreTests` class may read them. `make test-package` runs those classes in a test
/// process of their own. A full package run puts the main test process over the unified log's
/// volume limit, and a quarantined process reads none of its later entries.
public enum OwnLog {
  /// Reads the entries in `category` logged since `since`, again and again, until `complete`
  /// holds for them or ten seconds pass. It returns the last read either way.
  ///
  /// No documented guarantee says a store read sees an entry written just before it. So the test
  /// waits for the entries it expects, and then asserts on what it read. Each read takes about a
  /// second, so the loop needs no sleep.
  public static func entries(
    category: String, since: Date, until complete: ([OSLogEntryLog]) -> Bool
  ) throws -> [OSLogEntryLog] {
    let deadline = Date().addingTimeInterval(10)
    let matching = NSPredicate(
      format: "subsystem == %@ AND category == %@", "dev.uniterm.app", category)

    while true {
      let store = try OSLogStore(scope: .currentProcessIdentifier)
      let read = try store.getEntries(at: store.position(date: since), matching: matching)
        .compactMap { $0 as? OSLogEntryLog }

      if complete(read) || Date() >= deadline { return read }
    }
  }
}
