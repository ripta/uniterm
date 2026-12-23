import AppletKit

/// A bounded record of the handles a change of control ended, each with the change's number, so a
/// command that names one later is refused with the change named and not with a bare not-found.
///
/// A handle a run held ends with the run, and its name is gone from every table. The record keeps
/// the newest few, and the oldest leave first. A handle that left the record is refused as an
/// unknown one, as it was before the record existed.
@MainActor
final class EndedHandles {
  enum Kind: String {
    case injection
    case result
    case save
    case rule
    case breakpoint
  }

  /// A handle's name is unique only within its tab, or within the pane for a save.
  struct Key: Hashable {
    let kind: Kind
    let tab: AppletTabID?
    let id: String
  }

  /// The most entries kept. A policy value with no setting.
  static let limit = 256

  private var changes: [Key: UInt64] = [:]
  private var order: [Key] = []

  var count: Int { order.count }

  func record(_ key: Key, change: UInt64) {
    if changes.updateValue(change, forKey: key) != nil { order.removeAll { $0 == key } }

    order.append(key)

    while order.count > Self.limit { changes[order.removeFirst()] = nil }
  }

  /// The number of the change that ended the handle, or nil when none is recorded.
  func change(of key: Key) -> UInt64? { changes[key] }

  /// The tab closed, so nothing can name its handles any more.
  func forget(tabs: Set<AppletTabID>) {
    order.removeAll { key in
      guard let tab = key.tab, tabs.contains(tab) else { return false }

      changes[key] = nil

      return true
    }
  }
}

extension ChangeOfControl {
  /// A refusal of a command that names a handle. It says what the command was told before, and adds
  /// the change that ended the handle when one did.
  static func refusal(
    _ code: AppletCommandError.Code, _ text: String, change: UInt64?, ended what: String
  ) -> AppletCommandError {
    guard let change else { return AppletCommandError(code, text) }

    return AppletCommandError(
      code, "\(text). The pane's control changed (change of control \(change)), so \(what) ended")
  }
}
