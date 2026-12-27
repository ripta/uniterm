import Foundation

/// Renews the stored bookmark of a file that a pane already shows. A later load and a closing tab
/// cancel it, which withdraws its lookup.
@MainActor
public final class BookmarkRenewal {
  public private(set) var task: Task<Void, Never>?

  public init() {}

  /// `apply` runs only when the bookmark changed and the renewal is still wanted. The caller checks
  /// that its record still holds `source.bookmark`.
  public func start(
    _ source: ResolvedSource, using sources: SourceResolver,
    apply: @escaping @MainActor (Data?) -> Void
  ) {
    cancel()

    guard source.renewsBookmark else { return }

    task = Task {
      let renewed = await sources.renewedBookmark(of: source)

      guard !Task.isCancelled, renewed != source.bookmark else { return }

      apply(renewed)
    }
  }

  public func cancel() {
    task?.cancel()
  }
}
