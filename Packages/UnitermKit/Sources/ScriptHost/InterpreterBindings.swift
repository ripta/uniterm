import ControllerPackage
import ControllerTrust
import Foundation

/// What the binding store says for one script driver package, read when its launch is prepared.
public struct InterpreterBindingLookup: Sendable, Equatable {
  /// The absolute path the user bound earlier. Nil on a first launch.
  public let bound: String?

  /// False when a pick cannot be saved: the store is unreadable, newer, or absent. A pick then
  /// applies to one run, and the launch prompt says so.
  public let keeps: Bool

  /// Why the store is not used in full, for the user. Nil when it was read.
  public let notice: String?

  public init(bound: String?, keeps: Bool, notice: String?) {
    self.bound = bound
    self.keeps = keeps
    self.notice = notice
  }
}

/// What the window lists of the binding store.
public struct InterpreterBindingList: Sendable, Equatable {
  public let bindings: [InterpreterBinding]
  public let writable: Bool
  public let notice: String?
  public let unreadable: Int
}

/// The interpreter bindings, as the windows use them. The user is the only source of a binding.
/// A declaration never supplies one, and nor does a program.
@MainActor
public final class InterpreterBindings {
  public let changes = ChangeObservers()

  private let store: InterpreterBindingStore?

  public init(store: InterpreterBindingStore?) {
    self.store = store
  }

  /// Reads the store off the main actor and finds the one binding for `key`.
  public func lookUp(_ key: InterpreterBindingKey) async -> InterpreterBindingLookup {
    guard let store else {
      return InterpreterBindingLookup(
        bound: nil, keeps: false, notice: "This uniterm keeps no interpreter bindings.")
    }

    let state = await Task.detached { store.read() }.value

    return InterpreterBindingLookup(
      bound: state.bindings.first { $0.key == key }?.path, keeps: state.writable,
      notice: state.notice)
  }

  /// Every binding the store reads, for Controllers & Permissions.
  public func all() async -> InterpreterBindingList {
    guard let store else {
      return InterpreterBindingList(
        bindings: [], writable: false, notice: "This uniterm keeps no interpreter bindings.",
        unreadable: 0)
    }

    let state = await Task.detached { store.read() }.value

    return InterpreterBindingList(
      bindings: state.bindings, writable: state.writable, notice: state.notice,
      unreadable: state.unreadable)
  }

  /// Sets the one binding for `key`. Every other binding stays as it was. Returns why it could not
  /// save, for the user.
  @discardableResult
  public func bind(_ key: InterpreterBindingKey, to path: String) async -> String? {
    guard let store else { return "uniterm cannot save the interpreter now." }

    guard InterpreterEntry.isPath(path) else {
      return "The interpreter must be an absolute path with no \".\" or \"..\" part."
    }

    let binding = InterpreterBinding(key: key, path: path)
    let failure = await Task.detached { () -> String? in
      do {
        try store.bind(binding)

        return nil
      } catch {
        return "uniterm could not save the interpreter: \(error)"
      }
    }.value

    if failure == nil { changes.notify() }

    return failure
  }

  /// Removes the one binding for `key`. Returns why it could not, for the user.
  @discardableResult
  public func remove(_ key: InterpreterBindingKey) async -> String? {
    guard let store else { return "uniterm cannot save the interpreter now." }

    let failure = await Task.detached { () -> String? in
      do {
        try store.remove(key)

        return nil
      } catch {
        return "uniterm could not remove the interpreter binding: \(error)"
      }
    }.value

    if failure == nil { changes.notify() }

    return failure
  }
}
