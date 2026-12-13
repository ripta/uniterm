import Foundation

/// The committed scene, who owns it, and what each program has staged.
///
/// A run is a grant. The scene has one owner: the grant whose commit made it. While the owner is
/// live, another grant's commit is refused with an error that names the owner. Once the owner has
/// ended, another grant's commit is a new run's first commit and replaces the whole scene. A run
/// that is not the owner stages against a fresh canvas, so its ids never meet an earlier run's.
///
/// Changes staged over several commands land together on a commit, which bumps the revision. A
/// grant's staged changes go when it ends, when the user revokes it or clears the canvas under it,
/// or when the pane closes.
///
/// It is pure, so a test drives every rule without a view.
public struct CanvasBoard<Caller: Hashable & Sendable & CustomStringConvertible>: Sendable {
  /// Who owns the committed scene.
  public enum Ownership: Equatable, Sendable {
    /// Nothing has been committed.
    case none

    /// The grant whose commit made the scene, while it runs.
    case live(Caller)

    /// The scene is from a run that has ended. Its grant is nil for a scene that came back from a
    /// saved state, which no grant of this launch made.
    case ended(Caller?)
  }

  public private(set) var scene = CanvasScene()

  /// Counts commits, and every change the user makes to the scene. A click carries the revision it
  /// hit.
  public private(set) var revision = 0

  public private(set) var ownership = Ownership.none

  private struct Staging: Sendable {
    var scene: CanvasScene
    var bytes: Int
  }

  private var staging: [Caller: Staging] = [:]

  /// Why a live program's staged changes went while it kept running. Its next command hears it.
  private enum Notice: Sendable {
    case cleared
    case revoked
  }

  /// The live programs whose next command must hear why their staged changes went.
  private var notices: [Caller: Notice] = [:]

  /// Why the pane takes no drawing, or nil when it takes it. A canvas whose saved scene this build
  /// cannot read is locked, so nothing it commits can replace the file a newer build may read.
  public private(set) var lockReason: String?

  public init() {}

  /// A board showing a scene from a saved state, as from an earlier run that no grant of this
  /// launch made. A scene that holds anything is one revision, so a click on it never names the
  /// revision of a fresh canvas.
  public init(restoring scene: CanvasScene) {
    self.scene = scene
    revision = scene.isFresh ? 0 : 1
    ownership = scene.isFresh ? .none : .ended(nil)
  }

  /// A board that takes no drawing, for a pane whose saved scene this build cannot read.
  public init(lockedBecause reason: String) {
    lockReason = reason
  }

  /// Throws the refusal a locked pane gives, or nothing.
  private func checkUnlocked() throws(CanvasError) {
    guard let lockReason else { return }

    throw CanvasError(
      "this canvas's saved scene could not be read: \(lockReason). It is kept unchanged until a "
        + "build that reads it runs, so this pane takes no drawing. Nothing was staged. Draw on "
        + "a new canvas", kind: .refused)
  }

  /// The grant whose clicks the canvas takes now: the live owner, or nobody.
  public var clickRecipient: Caller? {
    if case .live(let owner) = ownership { return owner }
    return nil
  }

  /// True when the pane shows a scene that an ended run drew. It is marked as from an earlier run,
  /// and none of its shapes takes a click.
  public var showsEarlierRun: Bool {
    if case .ended = ownership { return !scene.isFresh }
    return false
  }

  /// The grant whose commit made the scene, live or ended.
  private var owner: Caller? {
    switch ownership {
    case .none: return nil
    case .live(let owner): return owner
    case .ended(let owner): return owner
    }
  }

  /// The bytes `caller` has staged and not committed.
  public func stagedBytes(of caller: Caller) -> Int { staging[caller]?.bytes ?? 0 }

  /// True while `caller` has changes waiting for a commit.
  public func hasStaged(_ caller: Caller) -> Bool { staging[caller] != nil }

  /// The scene `caller`'s next commit would produce.
  public func stagedScene(of caller: Caller) -> CanvasScene {
    staging[caller]?.scene ?? base(for: caller)
  }

  /// The owner's own scene, or a fresh canvas for any other grant.
  private func base(for caller: Caller) -> CanvasScene {
    owner == caller ? scene : CanvasScene()
  }

  // MARK: Program commands

  /// Lets a program's command through, or throws once when the user cleared the canvas or revoked
  /// the program since its last command. A read calls it too, so the program learns of it at its
  /// next command of any kind.
  public mutating func admit(_ caller: Caller) throws(CanvasError) {
    switch notices.removeValue(forKey: caller) {
    case nil:
      return

    case .cleared:
      throw CanvasError(
        "the user cleared the canvas with Clear Canvas, and the changes you staged were discarded. "
          + "Nothing ran. Draw again and commit", kind: .refused)

    case .revoked:
      throw CanvasError(
        "the user revoked this program's control, and the changes you staged were discarded. "
          + "Nothing ran. Draw again and commit", kind: .refused)
    }
  }

  /// Stages one command's changes for `caller`. `bytes` is what the command adds to the caller's
  /// staging. A command past the staging bound, or one whose change throws, leaves the staging as
  /// it was.
  ///
  /// `resetsStaging` is for a clear, after which the staged scene holds nothing of what came
  /// before, so its bytes no longer count.
  public mutating func stage(
    _ caller: Caller, bytes: Int, resetsStaging: Bool = false,
    _ change: (inout CanvasScene) throws -> Void
  ) throws(CanvasError) {
    try admit(caller)
    try checkUnlocked()

    var current = staging[caller] ?? Staging(scene: base(for: caller), bytes: 0)
    let total = (resetsStaging ? 0 : current.bytes) + bytes

    guard total <= CanvasLimits.maxStagedBytes else {
      throw CanvasError(
        "the changes staged and not committed would be \(total) bytes, and the most a program may "
          + "stage is \(CanvasLimits.maxStagedBytes) bytes. Nothing was staged. Commit what is "
          + "staged, then send the rest")
    }

    do {
      try change(&current.scene)
    } catch let error as CanvasError {
      throw error
    } catch {
      throw CanvasError("\(error)")
    }

    current.bytes = total
    staging[caller] = current
  }

  /// Commits `caller`'s staged changes as one revision, and returns it. A commit with nothing
  /// staged commits the scene the caller's staging would start from: its own scene again, or a
  /// fresh canvas for a new run.
  public mutating func commit(_ caller: Caller) throws(CanvasError) -> Int {
    try admit(caller)
    try checkUnlocked()

    if case .live(let live) = ownership, live != caller {
      throw CanvasError(
        "the canvas belongs to \(live), which is still running. Two programs cannot draw on one "
          + "canvas. Nothing was committed", kind: .refused)
    }

    let produced = staging[caller]?.scene ?? base(for: caller)

    try produced.checkCommittable()

    scene = produced
    revision += 1
    ownership = .live(caller)
    staging[caller] = nil

    return revision
  }

  /// The grant ended: its run ended, or it disconnected. Its staged changes go. A scene it owns
  /// stays, marked as from an earlier run.
  public mutating func grantEnded(_ caller: Caller) {
    staging[caller] = nil
    notices[caller] = nil

    if case .live(let live) = ownership, live == caller { ownership = .ended(caller) }
  }

  /// The user revoked the program, and it goes on running with this pane still its own. Its staged
  /// changes go, and its next command fails once with an error that says so. A scene it owns stays
  /// live, since the run has not ended.
  public mutating func revoked(_ caller: Caller) {
    staging[caller] = nil
    notices[caller] = .revoked
  }

  /// The pane closed, so every program's staged changes go.
  public mutating func discardAllStaging() {
    staging.removeAll()
    notices.removeAll()
  }

  // MARK: The user's commands

  /// The scene as it was, which an undo of the user's clear brings back.
  public struct Snapshot: Equatable, Sendable {
    public let scene: CanvasScene
  }

  /// True when Clear Canvas has something to clear. A locked pane has nothing it may clear.
  public var canClear: Bool { lockReason == nil && !scene.isFresh }

  /// The user's Clear Canvas: a clear and a commit, as one revision. A live owner's staged changes
  /// go, and its next command fails with an error that says the user cleared the canvas. The
  /// owner stays the owner. Returns what an undo brings back.
  ///
  /// A locked pane clears nothing, and returns its scene as it is.
  public mutating func clearByUser() -> Snapshot {
    let before = Snapshot(scene: scene)

    guard lockReason == nil else { return before }

    if case .live(let live) = ownership {
      staging[live] = nil
      notices[live] = .cleared
    }

    scene = CanvasScene()
    revision += 1

    return before
  }

  /// Brings back the scene a user's clear removed, as a new revision. The owner is left as it is
  /// now, since a clear never changes it and an owner that ended since stays ended. Returns what a
  /// redo clears again.
  public mutating func restore(_ snapshot: Snapshot) -> Snapshot {
    let before = Snapshot(scene: scene)

    scene = snapshot.scene
    revision += 1

    return before
  }
}
