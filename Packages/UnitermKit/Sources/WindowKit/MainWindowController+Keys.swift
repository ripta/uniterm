import AppKit
import AppletKit
import ControllerPackage
import PaneModel
import ScriptHost

/// A controller's key that reached the window: which controller, which pane, which of its
/// commands, and the key.
struct ControllerKeyTarget {
  let owner: GroupOwner
  let pane: NodeID
  let command: DeclaredCommand
  let key: ControllerKey
}

/// Who kept a key a controller also bound.
enum ControllerKeyWinner: Equatable {
  /// The user's own shortcut for a command.
  case remap(String)

  /// One of uniterm's window or edit commands.
  case uniterm(String)

  /// An item of the pane's applet, enabled or not.
  case applet(String)
}

// MARK: The controller's key

extension MainWindowController {
  /// The controller that may take keys in the pane, when there is one: the connection that owns the
  /// innermost group the pane is a member of, while the pane is not disconnected. The palette, the
  /// key route, and the badge all ask here, so they agree on who a pane's controller is.
  func liveCommandOwner(
    of pane: NodeID
  ) -> (owner: GroupOwner, authority: any ControllerAuthority)? {
    guard let authority = controllerAuthority, let owner = owner(of: pane),
      owner.kind == .connection, control(of: pane).access == .remoteControlled
    else { return nil }

    return (owner, authority)
  }

  /// The pane whose opted-in body holds the keyboard in its content, or nil. A find field, the
  /// contents sidebar, a message, a body that does not opt in, a sheet, and the palette all fall
  /// out here, since none sits inside the content of a body that opts in.
  func controllerKeyPane() -> NodeID? {
    guard let window, window.attachedSheet == nil,
      let responder = window.firstResponder as? NSView, !(responder is NSText),
      !(responder is NSTextField), let pane = paneArea.pane(containing: responder),
      let boundary = paneArea.applet(for: pane)?.view
    else { return nil }

    var view: NSView? = responder

    while let current = view {
      if let body = current as? any ControllerKeyBody, let content = body.controllerKeyContent,
        responder === content || responder.isDescendant(of: content)
      {
        return pane
      }

      view = current === boundary ? nil : current.superview
    }

    return nil
  }

  /// The pane whose controller's keys are live now: a member that holds the keyboard in an opted-in
  /// body, with a controller that bound at least one key.
  func liveKeysPane() -> NodeID? {
    guard let pane = controllerKeyPane(), let live = liveCommandOwner(of: pane),
      live.authority.controllerCommands(of: live.owner.id).contains(where: { !$0.keys.isEmpty })
    else { return nil }

    return pane
  }

  /// The controller command the key event triggers, when the event comes from an opted-in body of a
  /// member pane whose controller bound that key. Whether the key then reaches the controller is
  /// the route's decision, since uniterm's keys, the user's remaps, and the applet's keys come
  /// first.
  func controllerKeyTarget(for event: NSEvent) -> ControllerKeyTarget? {
    guard event.type == .keyDown, !SynthesizedEvents.contains(event),
      let pane = controllerKeyPane(),
      let live = liveCommandOwner(of: pane)
    else { return nil }

    let chord = KeyChord(event.charactersIgnoringModifiers ?? "", event.modifierFlags)

    for command in live.authority.controllerCommands(of: live.owner.id) {
      for key in command.keys where KeyChord(key) == chord {
        return ControllerKeyTarget(owner: live.owner, pane: pane, command: command, key: key)
      }
    }

    return nil
  }

  /// Records the invocation. False when the run no longer stands, so the key goes on to the pane.
  func deliverControllerKey(_ target: ControllerKeyTarget) -> Bool {
    let pane = placeIdentities.pane(target.pane, in: scriptWindowID)

    return controllerAuthority?.recordCommandEvent(
      connection: target.owner.id, command: target.command.name, pane: pane,
      window: placeIdentities.window(scriptWindowID), input: .key(target.key)) ?? false
  }

  /// Tells the user that a controller's key lost, once for each key in a run.
  func reportDroppedControllerKey(_ target: ControllerKeyTarget, winner: ControllerKeyWinner) {
    guard
      controllerAuthority?.noteDroppedKey(connection: target.owner.id, key: target.key) == true
    else { return }

    statusCenter.post(
      level: .warning,
      text: Self.droppedKeyText(
        controller: controllerName(target.owner), title: target.command.title, key: target.key,
        winner: winner))
  }

  static func droppedKeyText(
    controller: String, title: String, key: ControllerKey, winner: ControllerKeyWinner
  ) -> String {
    let holder: String

    switch winner {
    case .remap(let name):
      holder = "Your shortcut for \u{201C}\(PaletteText.neutralized(name))\u{201D}"
    case .uniterm(let name):
      holder = "uniterm\u{2019}s \u{201C}\(PaletteText.neutralized(name))\u{201D}"
    case .applet(let name):
      holder = "The pane\u{2019}s \u{201C}\(PaletteText.neutralized(name))\u{201D}"
    }

    let command = PaletteText.neutralized(title)
    let who = PaletteText.neutralized(controller)

    return "\(who) bound \(spell(key)) to \u{201C}\(command)\u{201D}. \(holder) holds that key, "
      + "so the controller does not get it. Remap that command, or revoke the controller from the "
      + "pane\u{2019}s badge."
  }

  /// A key as a menu shows it, such as `\u{2318}F`.
  static func spell(_ key: ControllerKey) -> String {
    let chord = KeyChord(key)

    return KeyEquivalentText.spell(key: chord.key, modifiers: chord.modifiers) ?? key.spelling
  }

  // MARK: The indicator

  /// What the pane's badge says about the controller's keys, or nil when they are not live in it.
  func keyTaking(for pane: NodeID) -> PaneControlMark.KeyTaking? {
    guard liveKeysPane() == pane, let live = liveCommandOwner(of: pane) else { return nil }

    let commands = live.authority.controllerCommands(of: live.owner.id)
    let shown = commands.prefix(PaneControlMark.KeyTaking.maximumCommands).map { command in
      let title = PaletteText.neutralized(command.title)

      return PaneControlMark.KeyTaking.Command(
        title: title.isEmpty ? command.name : title,
        keys: command.keys.map(Self.spell).joined(separator: " "))
    }

    return PaneControlMark.KeyTaking(
      controller: PaletteText.neutralized(controllerName(live.owner)), commands: Array(shown),
      more: max(0, commands.count - shown.count))
  }

  /// Moves the indicator when the keys went live in another pane or in none. Only the panes that
  /// changed redraw. The window calls it after each event and after an applet changes, which covers
  /// a body that a program swapped.
  func refreshKeyIndicator() {
    let now = liveKeysPane()

    guard now != keysLivePane else { return }

    let old = keysLivePane

    keysLivePane = now

    for pane in [old, now].compactMap({ $0 }) {
      paneArea.paneView(for: pane)?.controlMark = controlMark(for: pane)
    }
  }
}
