import Foundation

enum StoreWrite {
  /// Runs a store write off the main actor. A failure comes back as `"<failure>: <error>"` for the
  /// user, and a success as the write's value.
  static func run<T: Sendable>(
    _ failure: String, _ write: @escaping @Sendable () throws -> T
  ) async -> (value: T?, failure: String?) {
    await Task.detached { () -> (value: T?, failure: String?) in
      do {
        return (try write(), nil)
      } catch {
        return (nil, "\(failure): \(error)")
      }
    }.value
  }
}
