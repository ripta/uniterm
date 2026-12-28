import Foundation
import SourceAccess

/// What the app calls at launch for the local copies of files on other drives.
public enum LocalCopyCleanup {
  /// Removes what a uniterm that was ended while it made a copy left behind, off the main thread.
  public static func start() {
    DispatchQueue.global(qos: .utility).async { LocalCopy.removeLeftovers() }
  }
}
