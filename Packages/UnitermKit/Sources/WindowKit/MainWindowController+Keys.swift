import AppKit
import AppletKit
import ControllerPackage
import ExecDriver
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
  /// The commands a controller has live. A connection's are what its live run declared. A driver's
  /// are what the user allowed for its run, until the run ends or the user revokes it. A stopped
  /// controller has none, so its rows leave the palette, its keys reach the pane as if unbound, and
  /// its key indicator goes away. They return when its process runs again.
  func liveCommands(of owner: GroupOwner) -> [DeclaredCommand] {
    guard !isStopped(owner) else { return [] }

    switch owner.kind {
    case .connection:
      return controllerAuthority?.controllerCommands(of: owner.id) ?? []

    case .driver:
      guard let attachment = execAttachments.values.first(where: { $0.owner == owner }),
        !attachment.revoked
      else { return [] }

      return attachment.grantedCommands ?? []
    }
  }

  /// True while the controller's process is stopped, by its observed state. A connection reads the
  /// host's state, which the menu bar reads too. A driver reads its channel's.
  func isStopped(_ owner: GroupOwner) -> Bool {
    switch owner.kind {
    case .connection:
      return controllerAuthority?.controllerProcessState(owner.id).isStopped ?? false

    case .driver:
      return execAttachments.values.first(where: { $0.owner == owner })?.channel?.suspension
        .isSuspended ?? false
    }
  }

  /// The controllers of this window that read as stopped now: those with authority over a pane, and
  /// the drivers attached to a pane.
  func stoppedControllerOwners() -> Set<GroupOwner> {
    var stopped = Set<GroupOwner>()

    for pane in paneIDs {
      for owner in controllers(of: pane) where isStopped(owner) { stopped.insert(owner) }
    }

    for attachment in execAttachments.values {
      if let owner = attachment.owner, isStopped(owner) { stopped.insert(owner) }
    }

    return stopped
  }

  /// The driver attached to the pane while its run holds the commands grant. The pane counts
  /// whatever its access mode, since the user attached the driver and disconnecting never severs
  /// that.
  func anchorDriver(of pane: NodeID) -> GroupOwner? {
    guard let attachment = execAttachments[pane], let owner = attachment.owner,
      !attachment.revoked, attachment.grantedCommands != nil
    else { return nil }

    return owner
  }

  /// The owner of the innermost group the pane is a member of, when it may take commands there. A
  /// connection's pane must not be disconnected. A driver's pane must be one the driver may still
  /// address, which a disconnected anchor of its own does not change.
  func groupCommandOwner(of pane: NodeID) -> GroupOwner? {
    guard let owner = owner(of: pane) else { return nil }

    switch owner.kind {
    case .connection:
      guard controllerAuthority != nil, control(of: pane).access == .remoteControlled else {
        return nil
      }

      return owner

    case .driver:
      return driverMayAddress(pane, as: owner) ? owner : nil
    }
  }

  /// The controllers whose rows list in the pane: the driver attached to it, then the owner of its
  /// group. One that is both appears once. The palette, the key route, and the badge all ask
  /// here, so they agree on who a pane's controllers are.
  func commandOwners(of pane: NodeID) -> [GroupOwner] {
    var owners: [GroupOwner] = []

    for owner in [anchorDriver(of: pane), groupCommandOwner(of: pane)] {
      if let owner, !owners.contains(owner) { owners.append(owner) }
    }

    return owners
  }

  /// The one controller whose keys are live in the pane. A driver attached to the pane is the
  /// more specific claim, so it takes the keys alone while it holds the grant. The group owner's
  /// keys return the moment that grant ends. A suspended driver still holds the grant, so it stays
  /// the owner and takes no key. Its group owner's keys do not stand in for it.
  func keyOwner(of pane: NodeID) -> GroupOwner? {
    anchorDriver(of: pane) ?? groupCommandOwner(of: pane)
  }

  /// True when the controller still lists the command in the pane. A choice and a push both ask
  /// this at the moment they act, so a command that went stale since its row was built is never
  /// sent.
  func commandStands(owner: GroupOwner, name: String, in pane: NodeID) -> Bool {
    commandOwners(of: pane).contains(owner) && liveCommands(of: owner).contains { $0.name == name }
  }

  /// Hands the user's invocation to its controller, once the command is checked to stand. A
  /// connection's goes to its event buffer. A driver's is pushed on its channel. False when the
  /// controller no longer stands, and nothing is sent.
  func invoke(owner: GroupOwner, command: String, in pane: NodeID, input: CommandInput) -> Bool {
    guard commandStands(owner: owner, name: command, in: pane) else { return false }

    let identity = placeIdentities.pane(pane, in: scriptWindowID)

    switch owner.kind {
    case .connection:
      return controllerAuthority?.recordCommandEvent(
        connection: owner.id, command: command, pane: identity,
        window: placeIdentities.window(scriptWindowID), input: input) ?? false

    case .driver:
      guard let channel = execAttachments.values.first(where: { $0.owner == owner })?.channel
      else { return false }

      switch input {
      case .palette:
        return channel.pushInvocation(command: command, pane: identity, input: .palette)

      case .key(let key):
        return channel.pushInvocation(command: command, pane: identity, input: .key(key))

      case .menuBar:
        return false
      }
    }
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
        return keyOwnerReachesShownTab(of: pane) ? pane : nil
      }

      view = current === boundary ? nil : current.superview
    }

    return nil
  }

  /// Whether the pane's key owner may take keys from the tab the pane shows. A pane that holds
  /// several tabs shows one body, and a program that owns another tab of it has no claim on that
  /// body. A tab no program owns is the user's, and the pane's controller reaches it as before. A
  /// pane with one tab has no other tab to protect, so its key owner reaches it as before tabs.
  private func keyOwnerReachesShownTab(of pane: NodeID) -> Bool {
    guard let owner = keyOwner(of: pane), let applet = paneArea.applet(for: pane),
      applet.publishedTabs.all.count > 1,
      let owning = applet as? any TabOwning,
      let tabOwner = owning.tabOwner(of: applet.publishedTabs.selected)
    else { return true }

    return tabOwner == AppletCaller(grant: owner.description)
  }

  /// The pane whose controller's keys are live now: one that holds the keyboard in an opted-in
  /// body, with a controller that bound at least one key.
  func liveKeysPane() -> NodeID? {
    guard let pane = controllerKeyPane(), let owner = keyOwner(of: pane),
      liveCommands(of: owner).contains(where: { !$0.keys.isEmpty })
    else { return nil }

    return pane
  }

  /// The controller command the key event triggers, when the event comes from an opted-in body of a
  /// pane whose key owner bound that key. Whether the key then reaches the controller is the
  /// route's decision, since uniterm's keys, the user's remaps, and the applet's keys come first.
  func controllerKeyTarget(for event: NSEvent) -> ControllerKeyTarget? {
    guard event.type == .keyDown, !SynthesizedEvents.contains(event),
      let pane = controllerKeyPane(), let owner = keyOwner(of: pane)
    else { return nil }

    let chord = KeyChord(event.charactersIgnoringModifiers ?? "", event.modifierFlags)

    for command in liveCommands(of: owner) {
      for key in command.keys where KeyChord(key) == chord {
        return ControllerKeyTarget(owner: owner, pane: pane, command: command, key: key)
      }
    }

    return nil
  }

  /// Delivers the invocation. False when the controller no longer stands, so the key goes on to the
  /// pane.
  func deliverControllerKey(_ target: ControllerKeyTarget) -> Bool {
    invoke(
      owner: target.owner, command: target.command.name, in: target.pane,
      input: .key(target.key))
  }

  /// Whether this is the first time in the run that a press of the key lost to another owner.
  private func firstDrop(of key: ControllerKey, by owner: GroupOwner) -> Bool {
    switch owner.kind {
    case .connection:
      return controllerAuthority?.noteDroppedKey(connection: owner.id, key: key) == true

    case .driver:
      return execAttachments.values.first { $0.owner == owner }?.droppedKeys.insert(key).inserted
        == true
    }
  }

  /// Tells the user that a controller's key lost, once for each key in a run.
  func reportDroppedControllerKey(_ target: ControllerKeyTarget, winner: ControllerKeyWinner) {
    guard firstDrop(of: target.key, by: target.owner) else { return }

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
    guard liveKeysPane() == pane, let owner = keyOwner(of: pane) else { return nil }

    let commands = liveCommands(of: owner)
    let shown = commands.prefix(PaneControlMark.KeyTaking.maximumCommands).map { command in
      let title = PaletteText.neutralized(command.title)

      return PaneControlMark.KeyTaking.Command(
        title: title.isEmpty ? command.name : title,
        keys: command.keys.map(Self.spell).joined(separator: " "))
    }

    return PaneControlMark.KeyTaking(
      controller: PaletteText.neutralized(controllerName(owner)), commands: Array(shown),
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
