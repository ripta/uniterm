import Foundation
@_exported import HelperWire

/// The version and bounds of the messages between uniterm and its lookup helper.
///
/// The two sides compare `version` and nothing else. An app that is replaced while it runs can start
/// a helper from the newer build, and that helper serves while it speaks the same messages. So every
/// change to a message's layout or meaning raises the version.
public enum LookupProtocol {
  /// uniterm's own pairing with the helper in its bundle, and no program's contract.
  public static let version: UInt16 = 10

  public static let mismatchText =
    "The lookup helper and uniterm come from different versions. Relaunch uniterm."

  /// How many lookups one helper runs at once. A lookup stuck in the kernel keeps its place until
  /// it returns, and the thread that reads messages never makes a lookup.
  public static let maxConcurrentLookups = 8

  public static let maxPathBytes = 32 * 1024

  /// The most bytes of one name in a listing.
  public static let maxNameBytes = 4 * 1024

  public static let maxBookmarkBytes = 64 * 1024
  public static let maxTypeBytes = 1024
  public static let maxTextBytes = 512

  /// The most entries, and the most bytes of their names and types, one message of a listing
  /// carries.
  public static let maxBatchEntries = 512
  public static let maxBatchNameBytes = 128 * 1024

  public static let maxRequestBody = 128 * 1024

  /// The most names one `reach` asks about, and the most bytes of its message, which holds them
  /// all.
  public static let maxReachNames = 512
  public static let maxReachBody = 1024 * 1024
  public static let maxReplyBody = 256 * 1024
}
