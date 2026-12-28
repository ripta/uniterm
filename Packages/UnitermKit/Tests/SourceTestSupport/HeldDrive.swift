import Foundation
import SourceAccess
import XCTest

/// Every place of one drive, held by reads that do not return until `release`, as reads of a drive
/// that stopped answering are.
@MainActor
public final class HeldDrive {
  private let reads: DriveReads
  private let gate = DispatchSemaphore(value: 0)
  private var held: [Task<Void, any Error>] = []

  /// The drive of the files on `device`, which a test makes up to stand for a drive of its own.
  /// A test of the place a read leaves free holds fewer than all of them, with reads of that kind.
  public init(
    _ reads: DriveReads, device: UInt64, places: Int = DriveReads.placesPerDrive,
    as kind: ReadKind = .view
  ) async {
    self.reads = reads

    let identity = FileIdentity(device: device, inode: 1)
    let before = reads.held
    let gate = gate

    for _ in 0..<places {
      held.append(
        Task {
          try await reads.run(onDriveOf: identity, as: kind) { _ in
            gate.wait()
            gate.signal()
          }
        })
    }

    while reads.held < before + places { await Task.yield() }
  }

  public func release() async {
    gate.signal()

    for task in held { _ = await task.result }

    held = []
  }
}
