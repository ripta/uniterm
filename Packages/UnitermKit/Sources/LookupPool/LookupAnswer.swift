import Darwin
import Foundation
import LookupWire

/// Who asks, which settles the places a lookup may take and whether it waits for a drive.
public enum LookupAsker: Sendable, Equatable {
  /// A terminal's check of the folder it starts in. Some places are kept for these.
  case terminalCheck

  /// Anything else a pane waits for.
  case pane

  /// A request that no pane shows, such as a file open or a script call. It is refused, rather
  /// than kept waiting, while an ended helper remains for its drive.
  case noPane
}

/// What to look up. A path goes whole to the helper of the drive that holds it. A link on it is
/// followed by uniterm, so what it leads to is looked up by the helper of that drive.
public enum Lookup: Sendable {
  /// What is at a path. With `followsLink`, a link at the end is followed too.
  case info(LookupPath, followsLink: Bool)

  /// With a `watch`, the folder is watched before its first entry is read, and the watch reports
  /// from then on.
  case list(LookupPath, watch: LookupWatchHandle?)

  /// Watches one file. A folder is watched by the listing of it.
  case watch(LookupPath, target: LookupWatchTarget)
  case makeBookmark(LookupPath)

  /// The system finds the file wherever it now is, so only the caller can say which drive's helper
  /// should ask. `hint` is where the file was, and nil asks the startup disk's helper.
  case resolveBookmark(Data, hint: LookupPath?)

  case open(LookupPath)

  /// Whether a folder, and each of these names in it, still answers. No link or mount point among
  /// them is looked past, since each may lead to another drive.
  case reach(in: LookupPath, names: [Data])
}

/// What a lookup found. `at` is the path with every link on it followed.
public enum LookupValue: Sendable {
  case info(LookupInfo, at: LookupPath)

  /// The folder's entries all came before this.
  case listed(at: LookupPath)

  case bookmark(Data)
  case resolved(LookupPath, isStale: Bool)
  case opened(LookupFile, at: LookupPath)

  /// `elsewhere` holds, in rising order, where in the names asked about stand the links and mount
  /// points.
  case reached(at: LookupPath, elsewhere: [Int])

  /// The folder of a `reach` answered, and the name that stands at `row` could not be looked at.
  case unreached(row: Int, code: Int32)
}

/// The three answers to a lookup.
public enum LookupAnswer: Sendable {
  case yes(LookupValue)

  /// The file system's own refusal, such as a name that is not there.
  case no(LookupFailure)

  /// It could not be checked, so nothing may be concluded about the path.
  case unchecked(LookupUnchecked)

  /// A failure the helper reported. Only what a file system says about a path it really looked at
  /// is a no. Anything else, a server that did not answer included, leaves the path unchecked.
  public init(failure: LookupFailure) {
    if case .posix(let code) = failure, !failure.isAnswer {
      self = .unchecked(.failed(code))
    } else {
      self = .no(failure)
    }
  }
}

/// Why a lookup could not be done.
public enum LookupUnchecked: Sendable, Equatable {
  /// A helper that was ended for this drive is still held by the system.
  case driveNotAnswering

  case crashedAgain

  /// The drive's helper is not started again yet after repeated crashes, and the request cannot wait.
  case restarting

  /// The helper kept crashing while a folder was watched, so the watch was given up.
  case watchKeptStopping

  case cannotStart
  case versionMismatch
  case mountTableUnreadable

  /// Every place a drive has for drag checks is held by one that has not returned.
  case placesTaken

  /// A call failed in a way that says nothing about the path.
  case failed(Int32)

  /// The caller withdrew the lookup.
  case withdrawn

  /// uniterm is quitting.
  case quitting

  /// What to show a user.
  public var message: String {
    switch self {
    case .driveNotAnswering:
      return "The drive is not answering."

    case .crashedAgain:
      return "The lookup helper stopped again while looking this up."

    case .restarting:
      return "The lookup helper is restarting. Try again in a moment."

    case .watchKeptStopping:
      return "The lookup helper kept stopping, so this folder could not be watched or checked."

    case .cannotStart:
      return "The lookup helper could not start. Relaunch uniterm."

    case .versionMismatch:
      return LookupProtocol.mismatchText

    case .mountTableUnreadable:
      return "The list of drives could not be read."

    case .placesTaken:
      return "Earlier drags still wait for files that do not answer."

    case .failed(let code):
      switch code {
      case ETIMEDOUT, EIO, ESTALE, ENXIO, ENOTCONN, ECONNRESET, EHOSTDOWN, EHOSTUNREACH, ENETDOWN,
        ENETUNREACH:
        return "The drive is not answering."

      default:
        return "The lookup failed: \(String(cString: strerror(code)))."
      }

    case .withdrawn:
      return "The lookup was cancelled."

    case .quitting:
      return "uniterm is quitting."
    }
  }
}

/// Why a watch that was set up is gone.
public enum LookupWatchLoss: Sendable, Equatable {
  /// Its helper crashed. It is safe to watch again at once.
  case crashed

  /// Its helper was ended because it was stuck, or its drive is no longer mounted. A watch set up at
  /// once could stick the next helper.
  case ended

  /// Its helper crashed again and again, so the watch is not to be set up again unasked.
  case crashedAgain
}

/// What a folder's watch reports, in order.
public enum LookupWatchEvent: Sendable {
  case changed

  /// The watch is gone. A later listing that names it sets it up again.
  case lost(LookupWatchLoss)
}

/// Which waiting lookup of a drive goes first. A terminal's folder check goes before all of these.
///
/// `background` and `drag` calls share a cap, so neither ever takes every place.
public enum LookupPriority: Int, Sendable {
  /// Such as what a listed link leads to. These never take every place, so they leave room for a
  /// listing.
  case background

  case normal

  /// Such as the listing of the selected tab.
  case first

  /// A check of dragged files, which the main thread waits for. It does not wait behind calls sent
  /// again after a crash, and is refused at once when its drive's places for drags are all held by
  /// checks that did not return.
  case drag
}

/// What a lookup reports, in order.
public enum LookupEvent: Sendable {
  /// A listing's folder is open, and its entries follow. `realPath` is the path of the open folder.
  /// A second one starts the listing over, after a crash. `isWatched` is true when the listing's
  /// watch runs on this folder.
  case opened(realPath: LookupPath?, isWatched: Bool)

  /// A batch of a listing.
  case entries([LookupEntry])

  /// The listing starts over, so the entries so far are to be dropped.
  case restarted

  /// The watch is set up. `changed` follows for each change, and `watchLost` when it ends.
  case watching

  case changed
  case watchLost(LookupWatchLoss)

  /// The last event of a lookup, except a watch that was set up.
  case finished(LookupAnswer)
}
