import AppKit
import AppletKit
import ExecDriver
import LayoutKit
import PaneModel
import ScriptHost

// MARK: Pane control

extension MainWindowController {
  /// The pane's control as the window holds it.
  func control(of pane: NodeID) -> PaneControl {
    paneControls.control(of: pane)
  }

  /// The combinations the pane's applet type supports. A pane with no applet, or one whose type
  /// declares nothing, supports only disconnected access.
  func supportedControl(of pane: NodeID) -> Set<ControlCombination> {
    guard let applet = paneArea.applet(for: pane) else { return [.disconnected] }

    return AppletTypeDeclaration.supportedControl(forType: applet.typeID, in: appletTypes)
  }

  /// True when the user can enable remote control on the pane: it is disconnected now, and its
  /// applet type supports remote control with the driver the pane has now.
  func canEnableRemoteControl(_ pane: NodeID?) -> Bool {
    guard let pane, contains(pane: pane) else { return false }

    let control = control(of: pane)

    return control.access == .disconnected
      && supportedControl(of: pane).contains(
        ControlCombination(access: .remoteControlled, driver: control.driver))
  }

  func canDisconnect(_ pane: NodeID?) -> Bool {
    guard let pane, contains(pane: pane) else { return false }

    return control(of: pane).access == .remoteControlled
  }

  func canRevokeController(_ pane: NodeID?) -> Bool {
    guard let pane, contains(pane: pane) else { return false }

    return !controllers(of: pane).isEmpty
  }

  /// The controllers that have authority over the pane: the owners of the groups that hold it as
  /// a member or as their source, and the connections that act for it. An owner is a connection
  /// or a running driver. A driver running in the pane counts while its run holds a clipboard,
  /// browser, capture, commands, or read power, so a driver that owns no group can still be revoked
  /// from its own pane.
  func controllers(of pane: NodeID) -> Set<GroupOwner> {
    var found = Set<GroupOwner>()

    for group in paneArea.tree.enclosingGroups(of: pane) {
      guard let owner = group.owner, group.members.contains(pane) || group.source == pane
      else { continue }

      found.insert(owner)
    }

    if let controllerAuthority {
      for id in controllerAuthority.controllers(actingFrom: scriptWindowID, pane: pane) {
        found.insert(GroupOwner(connection: id))
      }
    }

    if let attachment = execAttachments[pane], let owner = attachment.owner, !attachment.revoked,
      attachment.holdsPower
    {
      found.insert(owner)
    }

    return found
  }

  /// True when the pane is a member of a group `owner` owns. Nesting grants nothing: the group
  /// must hold the pane as its own member. A group's source is not a member.
  func isMember(_ pane: NodeID, ofGroupOwnedBy owner: GroupOwner) -> Bool {
    paneArea.tree.enclosingGroups(of: pane).contains {
      $0.owner == owner && $0.members.contains(pane)
    }
  }

  /// True when a command from a connection, acting from `callerPane`, is accepted on the pane now.
  /// The pane is remote-controlled, and it is the caller's own pane or a member of a group the
  /// connection owns. The command path and the authority marker both ask this.
  func connectionMayAddress(_ pane: NodeID, from callerPane: NodeID?, as owner: GroupOwner) -> Bool
  {
    guard control(of: pane).access == .remoteControlled else { return false }

    return pane == callerPane || isMember(pane, ofGroupOwnedBy: owner)
  }

  /// Why an exec driver's run may not act beyond its own pane, or nil when it may. The run must
  /// still drive its pane, and the user must not have revoked it.
  enum DriverStanding {
    case ended
    case revoked
  }

  func driverStanding(of owner: GroupOwner) -> DriverStanding? {
    guard
      let (home, attachment) = execAttachments.first(where: { $0.value.owner == owner }),
      contains(pane: home)
    else { return .ended }

    return attachment.revoked ? .revoked : nil
  }

  /// Why a driver's command to a pane is refused once its standing allows it, or nil when the pane
  /// takes it: a member of a group the run owns, and remote-controlled.
  enum DriverMemberRefusal {
    case notMember
    case disconnected
  }

  func driverMemberRefusal(_ pane: NodeID, as owner: GroupOwner) -> DriverMemberRefusal? {
    guard contains(pane: pane), isMember(pane, ofGroupOwnedBy: owner) else { return .notMember }

    return control(of: pane).access == .remoteControlled ? nil : .disconnected
  }

  /// True when a command from the exec driver owning `owner` is accepted on the pane now, beyond
  /// the driver's own pane. The command path asks the two steps itself, to word each refusal. The
  /// marker asks them through this.
  func driverMayAddress(_ pane: NodeID, as owner: GroupOwner) -> Bool {
    driverStanding(of: owner) == nil && driverMemberRefusal(pane, as: owner) == nil
  }

  /// What the applet is told about its pane: who can act on its tabs, and which tabs a controller
  /// acts for. One value carries both, so a control change never shows one current and the other
  /// stale.
  func paneAuthority(for pane: NodeID, applet placed: (any Applet)? = nil) -> PaneAuthority {
    PaneAuthority(
      owners: grantedOwners(for: pane, applet: placed), controlling: controllingTabs(in: pane),
      drivers: driverNames(for: pane))
  }

  /// Who can act on the pane's tabs now, for the applet to mark them by. Each granted owner is
  /// asked the command path's own questions, so the marker never states authority a command would
  /// refuse. The pane's access mode, a controller's pending request, and a window question never
  /// enter it. An applet that takes neither commands nor sent content gets no owners. A driver's
  /// own pane gets none for the driver, since it commands the pane through its attached channel.
  private func grantedOwners(for pane: NodeID, applet placed: (any Applet)?) -> Set<AppletCaller> {
    Set(grantedOwnerSet(for: pane, applet: placed).map { AppletCaller(grant: $0.description) })
  }

  /// The owners `grantedOwners` names, as the window knows them. The tab menu resolves a marker's
  /// published grants against this set, so a grant that ended since the applet was told never
  /// shows in a menu.
  func grantedOwnerSet(for pane: NodeID, applet placed: (any Applet)? = nil) -> Set<GroupOwner> {
    guard control(of: pane).access == .remoteControlled,
      let applet = placed ?? paneArea.applet(for: pane), Self.takesCommandsOrContent(applet)
    else { return [] }

    var owners = Set<GroupOwner>()

    for group in paneArea.tree.enclosingGroups(of: pane) {
      guard let owner = group.owner, group.members.contains(pane) else { continue }

      switch owner.kind {
      case .connection:
        if connectionMayAddress(pane, from: nil, as: owner) { owners.insert(owner) }

      case .driver:
        if driverMayAddress(pane, as: owner) { owners.insert(owner) }
      }
    }

    if let controllerAuthority {
      for id in controllerAuthority.controllers(actingFrom: scriptWindowID, pane: pane) {
        let owner = GroupOwner(connection: id)

        if connectionMayAddress(pane, from: pane, as: owner) { owners.insert(owner) }
      }
    }

    return owners
  }

  /// True when the owner holds a group in this window.
  private func ownsGroup(_ owner: GroupOwner) -> Bool {
    paneArea.tree.groups.contains { $0.owner == owner }
  }

  /// The tabs of the pane that a controller acts for, with the names of those controllers. A
  /// connection counts while its binding would be accepted on its next call, and it passes the
  /// checks its commands pass: its own pane is remote-controlled, or it owns a group. The tab is
  /// the one its session root runs in.
  func controllingTabs(in pane: NodeID) -> [AppletTabID: [String]] {
    controllingOwners(in: pane).mapValues { $0.map(controllerName) }
  }

  /// The controllers behind `controllingTabs(in:)`, by owner, in the order it names them. The chip
  /// and the tab menu's chip items both come from this one computation, so they never disagree.
  func controllingOwners(in pane: NodeID) -> [AppletTabID: [GroupOwner]] {
    guard let controllerAuthority else { return [:] }

    var owners: [AppletTabID: [GroupOwner]] = [:]

    for id in controllerAuthority.controllers(actingFrom: scriptWindowID, pane: pane).sorted() {
      guard let root = controllerAuthority.controllerSessionRoot(id),
        let tab = sessionTabs[root]?.tab
      else { continue }

      let owner = GroupOwner(connection: id)

      guard control(of: pane).access == .remoteControlled || ownsGroup(owner) else { continue }

      owners[tab, default: []].append(owner)
    }

    return owners
  }

  /// The tab a program acts for in `pane`, from the root of its session: the tab whose session
  /// started that process, as the applet reported it. A root with no record, a root that belongs to
  /// another pane, a tab that has since closed, and a root whose session ended map to no tab. A
  /// program that runs in no tab of the pane, such as an external one, has none.
  func sourceTab(ofSessionRoot root: ProcessIdentity, in pane: NodeID) -> AppletTabID? {
    guard let entry = sessionTabs[root], entry.pane == pane,
      let applet = paneArea.applet(for: pane),
      applet.publishedTabs.contains(entry.tab)
    else { return nil }

    return entry.tab
  }

  /// The names of the exec driver attached to the pane, while it is attached, not revoked, and
  /// owns a group.
  func driverNames(for pane: NodeID) -> [String] {
    driverOwner(for: pane).map { [controllerName($0)] } ?? []
  }

  /// The exec driver attached to the pane, while it is attached, not revoked, and owns a group.
  func driverOwner(for pane: NodeID) -> GroupOwner? {
    guard let attachment = execAttachments[pane], let owner = attachment.owner,
      !attachment.revoked, ownsGroup(owner)
    else { return nil }

    return owner
  }

  /// True when the applet accepts a controller's command or content for its tab. It handles
  /// applet commands, or it replaces its source and does not own its input, the test `send` runs.
  static func takesCommandsOrContent(_ applet: any Applet) -> Bool {
    if applet is any AppletCommandHandling { return true }

    return applet is any SourceReplacing && !(applet is any InputOwning)
  }

  /// The live owner of the innermost group the pane is a member of, when there is one.
  func owner(of pane: NodeID) -> GroupOwner? {
    paneArea.tree.enclosingGroups(of: pane).last { $0.members.contains(pane) }?.owner
  }

  /// The panes of one applet type that the user's own opens and commands may land in, in the order
  /// given. A pane inside a group a controller owns is never one. Every walk over the window's
  /// panes for a user filters through here, so they agree on what a controller's group keeps out.
  func userCandidates(appletTypeID: String, in order: [NodeID]) -> [NodeID] {
    order.filter { pane in
      paneArea.applet(for: pane)?.typeID == appletTypeID && owner(of: pane) == nil
    }
  }

  /// Lets programs the trust rules allow drive the pane. Only the user does this, and only on a
  /// pane whose applet type supports it.
  ///
  /// The applet takes its new control before the window records the mode, so its clipboard policy
  /// is in place before any call can reach the pane. Both happen on the main actor with nothing
  /// suspended between them.
  func enableRemoteControl(_ pane: NodeID?) {
    guard let pane, canEnableRemoteControl(pane), let applet = paneArea.applet(for: pane) else {
      return
    }

    var table = paneControls
    let control = table.set(.remoteControlled, for: pane)

    applet.controlDidChange(control)
    paneControls = table
    handBackMarkedTabs(of: pane, to: owner(of: pane))
    dispatcher.revalidatePending()

    refreshControlMarks()
    onLayoutChange?()
  }

  /// Refuses every other program's call to the pane from now on. A call that waits for the pane,
  /// or that the app has not read yet, checks again when it runs, so it is refused too. The
  /// pane's own outbound calls to panes its controller owns are not affected.
  func disconnect(_ pane: NodeID?) {
    guard let pane, contains(pane: pane) else { return }

    let control = paneControls.set(.disconnected, for: pane)

    pushControl(control, to: pane)
    refreshControlMarks()
    onLayoutChange?()
  }

  /// Ends the authority of every controller over the pane: its live grant, its calls still
  /// waiting, and the groups it owns, in every window. The groups and their panes stay, with no
  /// owner. The pane's own mode stays as it is.
  ///
  /// A driver that owns a group loses it, and its run is marked revoked. It keeps the channel the
  /// user attached to its own pane.
  func revokeController(_ pane: NodeID?) {
    guard let pane, contains(pane: pane) else { return }

    let owners = controllers(of: pane)

    guard !owners.isEmpty else { return }

    end(owners, revokedFrom: pane)
  }

  /// True when `owner` is still a controller the pane's badge would name.
  func canRevokeController(owner: GroupOwner, of pane: NodeID?) -> Bool {
    guard let pane, contains(pane: pane) else { return false }

    return controllers(of: pane).contains(owner)
  }

  /// Ends one controller's authority, as `revokeController(_:)` ends each controller of the pane.
  /// Every other controller of the pane keeps its grant, its groups, and its waiting work. When the
  /// owner is no longer a controller of the pane, nothing changes and a notice says so.
  func revokeController(owner: GroupOwner, of pane: NodeID?) {
    guard let pane, canRevokeController(owner: owner, of: pane) else {
      return postControllerGone()
    }

    end([owner], revokedFrom: pane)
  }

  func postControllerGone() {
    statusCenter.post(
      level: .warning, text: "That controller has already ended. Nothing was revoked.")
  }

  private func end(_ owners: Set<GroupOwner>, revokedFrom pane: NodeID) {
    let connections = Set(owners.compactMap(\.connection))

    controllerAuthority?.revokeControllers(connections)

    // Applets hear the end before any driver is marked revoked. A revoked driver's authority
    // refuses its waiting replies at the next revalidation, so an applet that ends its own waits,
    // such as a save that fails its wait as ended, must answer them first.
    for owner in owners { grantDidEnd(of: owner) }

    // A revoked driver keeps its own pane and its own-pane grant, so that grant has not ended. The
    // pane hears of the revoke apart from a grant's end, and only an applet that drops run state on
    // a revoke acts on it.
    for attachment in execAttachments.values {
      if let owner = attachment.owner, owners.contains(owner), let grant = attachment.ownGrant {
        attachment.drivenApplet?.driverWasRevoked(grant)
      }
    }

    for attachment in execAttachments.values {
      if let owner = attachment.owner, owners.contains(owner) {
        let heldCommands = attachment.grantedCommands != nil
        let heldRead = attachment.readGrant != nil

        attachment.revoked = true
        let ended = AppletCommandError(
          .refused, "the user revoked this driver's control", reason: ExecCaptureReasons.ended)

        attachment.channel?.failHeldReads(ended)
        attachment.channel?.replaceQueuedCaptureReads(with: ended)
        endDriverPowers(of: attachment)

        if heldCommands { attachment.channel?.endCommands(because: .revoked) }

        if heldRead {
          attachment.readState = .ended
          attachment.channel?.endRead(because: .revoked)
        }
      }
    }

    for owner in owners { ownerEnded(owner) }

    pushControl(paneControls.bump(pane), to: pane)
    refreshControlMarks()
  }

  /// A connection's authority ended. Its groups in this window lose their owner.
  func controllerEnded(_ id: UInt64) {
    adoptionRunEnded(id)
    ownerEnded(GroupOwner(connection: id))
  }

  /// An owner's authority ended. Its groups in this window lose their owner, and each pane that
  /// was a member gets a new generation, so a permission asked under the owner is stale. A launch
  /// that has not started in such a pane is withdrawn, since the controller that staged it no
  /// longer stands behind it.
  func ownerEnded(_ owner: GroupOwner) {
    if let connection = owner.connection { adoptionRunEnded(connection) }

    let released = paneArea.releaseOwner(owner)

    grantDidEnd(of: owner)

    for pane in released where contains(pane: pane) {
      pushControl(paneControls.bump(pane), to: pane)
      launchAuthority.withdraw(
        target: ExecLaunchAuthority.Target(window: scriptWindowID, pane: pane))
      endUnstartedLaunch(in: pane)
    }

    dispatcher.revalidatePending()
    programCapturesEnded(owner: owner)
    refreshControlMarks()

    // Ownership decides which panes a foreign row may walk to. Only a change of ownership updates
    // the rows here, since the mark refresh also runs while a tab exits and would retitle its row
    // before the tab closes.
    updateCommandPaletteInPlace()
  }

  /// Tells every pane's applet that the owner's grant ended.
  private func grantDidEnd(of owner: GroupOwner) {
    let grant = AppletCaller(grant: owner.description)

    for pane in paneIDs {
      paneArea.applet(for: pane)?.grantDidEnd(grant)
    }
  }

  /// Hands the pane's applet its new control. Every change of an existing pane's control issues a
  /// new generation, so this is also where waiting replies are checked again. A path that changes
  /// control cannot forget to.
  ///
  /// Two kinds of path do not call it. `enableRemoteControl` must hand the applet its control
  /// before the window records the mode, so it checks waiting replies itself once the mode is
  /// recorded. A pane being created has no waiting reply yet, since no call can name a pane that
  /// is not in the tree, so those paths hand the applet its first control directly.
  func pushControl(_ control: PaneControl, to pane: NodeID) {
    paneArea.applet(for: pane)?.controlDidChange(control)
    handBackMarkedTabs(of: pane, to: owner(of: pane))
    dispatcher.revalidatePending()

    // A driver's capture of the pane it drives counts whatever the pane's mode is.
    let drivers = execAttachments[pane]?.owner.map { AppletCaller(grant: $0.description) }

    programCapturesEnded(pane: pane, keeping: drivers)
  }

  func runControlAction(_ action: PaneControlAction, on pane: NodeID) {
    switch action {
    case .enable: enableRemoteControl(pane)
    case .disconnect: disconnect(pane)
    case .revoke: revokeController(pane)
    case .revokeOne(let owner): revokeController(owner: owner, of: pane)
    case .suspend(let target): suspend(target)
    case .resume(let target): resume(target)
    case .adopt(let owner): giveGroup(of: pane, to: owner)
    }
  }

  /// What a saved layout keeps of the pane's control.
  ///
  /// A control read from a file is written back as its bytes, whatever they hold, until the pane's
  /// control changes in this build. That covers one this build cannot read, and a declaration a
  /// placeholder could not take.
  ///
  /// Any other control is the one made in this build: the mode the pane has now, or the intent it
  /// was restored with while the user has left it disconnected, and its exec declaration with no
  /// environment value.
  func savedControl(of pane: NodeID) -> SavedPaneControl {
    if let held = paneControls.intent(of: pane), held.verbatim != nil { return held }

    let control = control(of: pane)
    let access =
      control.access == .disconnected
      ? paneControls.intent(of: pane)?.access ?? .disconnected : control.access

    return SavedPaneControl(
      access: access, driver: .none, exec: execAttachments[pane]?.declaration)
  }

  /// Gives a pane that arrived by a move or a reopen the control it was saved with. Its mode shows
  /// as after a launch and never goes live, and any bytes it held are written back as they were.
  func carry(_ control: SavedPaneControl, to pane: NodeID) {
    guard contains(pane: pane) else { return }

    paneControls.remember(control, for: pane)
    refreshControlMarks()
  }

  private func savedIntent(of pane: NodeID) -> PaneAccessMode? {
    guard let access = paneControls.intent(of: pane)?.access, access != .disconnected else {
      return nil
    }

    return access
  }

  /// Tells every pane's badge what to show.
  func refreshControlMarks() {
    onInspectableChange?()
    revalidateAdoptions()

    for pane in paneArea.tree.paneIDs {
      paneArea.paneView(for: pane)?.controlMark = controlMark(for: pane)
      paneArea.paneView(for: pane)?.askingMark = askingMark(for: pane)

      if let applet = paneArea.applet(for: pane) {
        applet.authorityDidChange(paneAuthority(for: pane, applet: applet))
        drawPaneMarkers(of: applet, in: pane)
      }
    }

    keysLivePane = liveKeysPane()
    onSuspensionChange?()
    dropStaleControllerRows()
  }

  /// The badge's mark for a pane, from the control table, the tree, and the live controllers.
  func controlMark(for pane: NodeID) -> PaneControlMark {
    let control = control(of: pane)
    let memberships = paneArea.tree.enclosingGroups(of: pane).filter { $0.members.contains(pane) }
    let owner = memberships.last?.owner

    var mark = PaneControlMark(
      access: control.access, driver: control.driver,
      owner: owner.map(controllerName),
      inUnownedGroup: !memberships.isEmpty && owner == nil,
      savedIntent: control.access == .disconnected ? savedIntent(of: pane) : nil,
      enableAvailable: canEnableRemoteControl(pane), revokeAvailable: canRevokeController(pane))

    if let owner, owner.kind == .connection {
      mark.ownerOrigin = controllerAuthority?.controllerOriginLine(owner.id)
    }

    mark.ownerMenuName = owner.map(controllerMenuName)
    mark.holdsUnreadControl = paneControls.intent(of: pane)?.isReadable == false

    mark.controllers = controllers(of: pane).sorted().map(controllerName)
    mark.controllerLines = controllerLines(for: pane)
    mark.revocations = revocations(for: pane)
    mark.keys = keyTaking(for: pane)
    mark.reads = readTaking(for: pane)

    if let group = unownedGroup(of: pane) {
      let waiting = Set(
        adoptionRequests.requests.filter { $0.window == scriptWindowID && $0.group == group.id }
          .map(\.connection))

      let candidates = adoptionCandidates().filter {
        $0.connection.map { !waiting.contains($0) } ?? true
      }
      let tabs =
        candidates.isEmpty
        ? "" : AdoptionRequestText.tabOffer(adoptionMembers(of: group)).subtitle

      mark.adoptions = candidates.map {
        PaneControlMark.Adoption(owner: $0, name: controllerName($0), tabSummary: tabs)
      }
    }

    mark.adoptionLines = adoptionLines(for: pane)

    return mark
  }

  /// One revoke entry per controller of the pane, in the order the badge lists them. The badge's
  /// items and the palette's entries both come from this, so they name the same controllers.
  func revocations(for pane: NodeID) -> [PaneControlMark.Revocation] {
    let lines = controllerLines(for: pane)

    return controllers(of: pane).sorted().map { owner in
      let target = suspendTarget(of: owner)

      return PaneControlMark.Revocation(
        owner: owner, name: controllerName(owner), menuName: controllerMenuName(owner),
        reach: revocationReach(of: owner, from: pane),
        suspend: target.flatMap { target in lines.first { $0.target == target } })
    }
  }

  /// What a one-controller revoke ends, in words. A driver is named by its applet type and this
  /// window, since its owner number is unique only within its window. In its own pane the revoke
  /// keeps the channel the user attached. Elsewhere, as for a connection, its grant ends in every
  /// window. A driver always has an attachment while it owns a group or a grant, so the type-less
  /// wording is only a guard.
  func revocationReach(of owner: GroupOwner, from pane: NodeID) -> String {
    guard owner.kind == .driver else { return PaneControlMark.connectionRevocationReach }

    let attachment = execAttachments.first { $0.value.owner == owner }
    let type = attachment.flatMap { paneArea.applet(for: $0.key) }.flatMap { applet in
      appletTypes.first { $0.typeID == applet.typeID }?.displayName
    }
    let place = type.map { "\($0) driver in this window." } ?? "Driver in this window."

    if attachment?.key == pane {
      return "\(place) Ends its groups and grants. It keeps driving this pane."
    }

    return "\(place) \(PaneControlMark.connectionRevocationReach)"
  }

  /// What a menu item calls an owner: its name alone for the title, and what tells it apart, its
  /// kind, ID, driver number, and PID, for the item's second line. A title alone may match another
  /// controller's, so the detail always shows beside it.
  func controllerMenuName(_ owner: GroupOwner) -> ControllerMenuName {
    switch owner.kind {
    case .connection:
      guard let parts = controllerAuthority?.controllerNameParts(owner.id) else {
        return ControllerMenuName(title: controllerName(owner), detail: nil)
      }

      var detail: [String] = []

      if let kind = parts.kind {
        let words = kind + (parts.id.map { " " + $0 } ?? "")
        detail.append(words.prefix(1).uppercased() + words.dropFirst())
      }

      if let pid = parts.pid { detail.append("PID \(pid)") }

      return ControllerMenuName(
        title: parts.name, detail: detail.isEmpty ? nil : detail.joined(separator: " \u{00B7} "))

    case .driver:
      guard let attachment = execAttachments.values.first(where: { $0.owner == owner }) else {
        return ControllerMenuName(title: "\(owner)", detail: nil)
      }

      var detail = ["Driver \(owner.id)"]

      if let pid = attachment.channel?.pid { detail.append("PID \(pid)") }

      return ControllerMenuName(
        title: attachment.program, detail: detail.joined(separator: " \u{00B7} "))
    }
  }

  /// What pane chrome calls an owner: a connection's script and PID, or a driver's program.
  func controllerName(_ owner: GroupOwner) -> String {
    switch owner.kind {
    case .connection:
      return controllerAuthority?.controllerName(owner.id) ?? "\(owner)"

    case .driver:
      let attachment = execAttachments.values.first { $0.owner == owner }

      return attachment.map { Self.driverName(of: $0) } ?? "\(owner)"
    }
  }

  /// What the host calls a driver's run: its program, its owner number, which is unique within the
  /// window, and its PID while it runs. Two drivers of one program read differently, since a title
  /// cannot tell them apart. A run that has not started has no number yet.
  static func driverName(of attachment: ExecAttachment) -> String {
    driverName(of: attachment, pid: attachment.channel?.pid)
  }

  /// The same name for a PID the caller already holds. The channel issues its status producer as
  /// the child spawns, and passes the PID it just got.
  static func driverName(of attachment: ExecAttachment, pid: pid_t?) -> String {
    guard let owner = attachment.owner else { return "\(attachment.program) (driver)" }

    guard let pid else { return "\(attachment.program) (driver \(owner.id))" }

    return "\(attachment.program) (driver \(owner.id), PID \(pid))"
  }
}
