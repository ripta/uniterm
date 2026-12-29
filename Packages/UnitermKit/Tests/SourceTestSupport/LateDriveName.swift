import LookupWire
import SourceAccess
import Synchronization

/// Reads whose lookups reach a drive named `share` only once the wait before a viewer's opening words
/// are drawn again has passed, as with a lookup that has a link to follow first.
public final class LateDriveName: Sendable {
  private let found = Mutex<LookupWaitDrive?>(nil)

  public init() {}

  public func reads() -> DriveReads {
    let reads = DriveReads(
      volumes: { [] },
      openingPause: { self.found.withLock { $0 = .named("share") } })

    reads.askLookups { _ in self.found.withLock { $0 } }

    return reads
  }
}
