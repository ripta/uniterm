import Foundation

/// The bounds on what the browser admits as rule lists, and the budget they come from.
///
/// WebKit parses a rule list for the compile call on the calling thread, so the main thread pays for
/// every byte handed over. The cost grows in a line: about 9 ms for each MiB in a debug build, and
/// 40 ms for a 4.5 MiB list the size of a starter list. The budget is 100 ms of one uninterrupted
/// main-thread turn, the point past which a window stops feeling immediate. An 8 MiB list takes
/// about 70 ms of that.
///
/// A compiled list takes about 1.8 times its source on disk, so the stored bounds count source bytes
/// and leave room for the compiled copies.
public enum ContentBlockingBounds {
  /// The most bytes one list may hold.
  public static let maxListBytes = 8 * 1024 * 1024

  /// The most bytes every source together may hold.
  public static let maxTotalBytes = 32 * 1024 * 1024

  /// The most sources the catalog holds, counting the ones this build cannot read.
  public static let maxSources = 16

  /// The most rules one list may hold. It is WebKit's own bound, checked here so the message comes
  /// before the main thread pays for a compile that must fail.
  public static let maxRules = 150_000

  /// The most bytes the catalog file may hold.
  public static let maxCatalogBytes = 4 * 1024 * 1024

  public static let maxNameLength = 80

  /// The longest address a subscription may name.
  public static let maxSubscriptionURLBytes = 2048

  /// The longest entity tag and modified date a subscription keeps. A longer one is not kept, and
  /// the next request carries no validator of that kind.
  public static let maxETagBytes = 512
  public static let maxModifiedBytes = 64

  /// The longest error a subscription keeps for the manager.
  public static let maxErrorLength = 200

  /// The most failures in a row a subscription counts. Backoff stops growing long before it.
  public static let maxFailures = 1000

  /// The most redirects one fetch follows.
  public static let maxRedirects = 5

  /// How long one fetch may take, from the request to the last byte, and how long it may wait with
  /// no byte arriving.
  public static let fetchSeconds: Double = 120
  public static let fetchIdleSeconds: Double = 30
}

/// Why a list was not admitted, or why the catalog could not do what the user asked.
public enum ContentBlockingError: Error, Equatable, LocalizedError, Sendable {
  case empty
  case tooLarge(bytes: Int)
  case notUTF8
  case invalidJSON(String)
  case notARuleList(String)
  case tooManyRules(Int)
  case catalogFull(String)
  case compileFailed(String)
  case storeUnavailable
  case storedByNewerBuild
  case writeFailed(String)
  case unreadable(String)
  case builtInList
  case subscriptionURL(String)
  case duplicateSubscription
  case subscriptionsUnavailable
  case fetchFailed(String)
  case notAFilterList(String)
  case conversionFailed(String)
  case convertersUnavailable

  public var errorDescription: String? {
    switch self {
    case .empty:
      return "The file is empty."

    case .tooLarge(let bytes):
      let limit = ContentBlockingBounds.maxListBytes / (1024 * 1024)
      let size = bytes / (1024 * 1024)

      return "The list is \(size) MiB. The most the browser takes is \(limit) MiB."

    case .notUTF8:
      return "The file is not text in UTF-8."

    case .invalidJSON(let reason):
      return "The file is not valid JSON: \(reason)"

    case .notARuleList(let reason):
      return "The file is not a WebKit content rule list: \(reason)"

    case .tooManyRules(let count):
      return "The list holds \(count) rules. The most WebKit takes is "
        + "\(ContentBlockingBounds.maxRules)."

    case .catalogFull(let reason):
      return reason

    case .compileFailed(let reason):
      return "WebKit could not compile the list: \(reason)"

    case .storeUnavailable:
      return "The browser has no place to keep rule lists."

    case .storedByNewerBuild:
      return "The saved lists came from a newer uniterm, so this one leaves them alone. Update "
        + "uniterm to change them."

    case .writeFailed(let reason):
      return "The list could not be saved: \(reason)"

    case .unreadable(let reason):
      return "The list could not be read: \(reason)"

    case .builtInList:
      return "The starter list is part of uniterm. It cannot be removed."

    case .subscriptionURL(let reason):
      return reason

    case .duplicateSubscription:
      return "That address is already subscribed."

    case .subscriptionsUnavailable:
      return "This browser has no way to fetch a list."

    case .fetchFailed(let reason):
      return "The list could not be fetched: \(reason)"

    case .notAFilterList(let reason):
      return reason

    case .conversionFailed(let reason):
      return "The list could not be converted: \(reason)"

    case .convertersUnavailable:
      return "This browser has no way to convert a filter list."
    }
  }
}

extension ContentBlockingError {
  /// The error as this type. A catch block's error is `any Error` until the compiler can prove its
  /// type, so a block that rethrows this type converts first.
  public init(_ error: any Error) {
    self = (error as? ContentBlockingError) ?? .unreadable(String(describing: error))
  }
}
