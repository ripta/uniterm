/// Whether a call gives the page a user's activation, and for which program.
///
/// A page that holds activation can open a window and enter fullscreen. When the call is a program's,
/// the host must learn that, so the window and the entry are charged to that program. A call that
/// gives activation therefore names the mark that tells the host, and a call that names none gives
/// the page nothing.
///
/// The mark runs where the call is sent, not where the command arrives. A call that waits for an
/// earlier one, or for the bridge, marks the tab only when it goes out.
public enum PageActivation {
  case none

  /// The call gives the page activation for a program. `mark` records that on the tab.
  case forProgram(mark: @MainActor () -> Void)

  public var isForProgram: Bool {
    if case .forProgram = self { return true }

    return false
  }

  @MainActor
  func noteSent() {
    if case .forProgram(let mark) = self { mark() }
  }
}
