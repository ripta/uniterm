import AppletKit
import ControllerPackage
import ControllerTrust
import PaneModel
import ScriptHost

/// What a run that asked to adopt was told about a group it was not offered. The badges show it
/// while the run is live. The reason is read from the live tree each time, never kept.
struct AdoptionNote: Equatable {
  enum Kind: Equatable {
    /// A group matched, and cannot be adopted as it stands.
    case blocked

    /// A restored group sits on the run's pane and its record is not this run's.
    case mismatch
  }

  let group: NodeID
  let kind: Kind
}

/// How an adopt call ended, before the script layer words it.
enum AdoptionOutcome: Equatable {
  case noneWaiting
  case cannotAdopt
  case denied
  case deniedEarlier
  case withdrawn
  case allowed([NodeID])
}

// MARK: Group records

extension MainWindowController {
  /// The selector a group's record takes for `owner`, or nil when the group should have none. The
  /// owner must be a connection with a live verified run that acts from the group's source pane in
  /// this window, since the adopt call can never offer the group to any other.
  func recordSelector(for owner: GroupOwner?, source: NodeID?) -> ControllerSelector? {
    guard let owner, let id = owner.connection, let source, let authority = controllerAuthority,
      authority.controllers(actingFrom: scriptWindowID, pane: source).contains(id),
      let facts = authority.controllerAdoptionFacts(id)
    else { return nil }

    return ControllerSelector.groupSelector(for: facts.identity)
  }

  /// Takes a record for each group that appeared since the last tree change. A group is recorded
  /// when it is made, so a run that ends before the layout is saved still leaves its record.
  func recordNewGroups() {
    for group in paneArea.tree.groups where knownGroups.insert(group.id).inserted {
      groupRecords.set(recordSelector(for: group.owner, source: group.source), for: group.id)
    }
  }
}

// MARK: Adopting a restored group

extension MainWindowController {
  static let undeclaredAdoptionRefusal = ScriptCallError.refused(
    "uniterm cannot verify which script or controller this program is, so it cannot ask to adopt "
      + "a group. To make a script able to, declare it with (declare-permissions ...) in a script "
      + "file. To hand a group over by hand, use Give Group on the pane's control badge.")

  static let ownsGroupAdoptionRefusal = ScriptCallError.refused(
    "This program already owns a group around its pane, so it has nothing restored to adopt. "
      + "Nothing changed.")

  /// The key a denial of this group's adoption by this selector is kept under.
  private func denialKey(group: NodeID, selector: ControllerSelector) -> PermissionRequests.Key {
    let record = selector.groupRecord
    let power = [record?.artifact, record?.kind, record?.id, record?.value]
      .map { $0 ?? "" }.joined(separator: "|")

    return PermissionRequests.Key(
      requester: .restoredGroup(window: scriptWindowID, group: group.rawValue),
      power: "adopt-group|\(power)")
  }

  /// Why a restored group cannot be adopted as it stands, or nil when Allow would leave its run
  /// able to lay it out. It is read from the live tree and panes each time.
  func adoptionBlock(of group: PaneModel.Group, source: NodeID) -> String? {
    if !group.content.groups.isEmpty { return "A group is nested inside it." }

    let own = group.members.union([source])

    if let foreign = group.content.paneIDs.first(where: { !own.contains($0) }) {
      return "\(shownTitle(of: foreign)) sits inside it and is not one of its panes."
    }

    for member in group.members.sorted() {
      let control = control(of: member)

      if control.access == .remoteControlled { continue }

      let supported = supportedControl(of: member).contains(
        ControlCombination(access: .remoteControlled, driver: control.driver))

      guard supported else { return "\(shownTitle(of: member)) cannot take remote control." }

      if paneControls.intent(of: member)?.access != .remoteControlled {
        return "\(shownTitle(of: member)) is disconnected."
      }
    }

    return nil
  }

  private func shownTitle(of pane: NodeID) -> String {
    "\u{201C}\(LaunchApprovalText.escaped(paneArea.applet(for: pane)?.title ?? "A pane"))\u{201D}"
  }

  /// The restored group on `source` that a run's record matches, innermost first, and the matching
  /// groups outside it.
  private func matchingGroups(on source: NodeID, for identity: ControllerIdentity) -> (
    candidates: [PaneModel.Group], matched: [PaneModel.Group]
  ) {
    let candidates = paneArea.tree.enclosingGroups(of: source).filter {
      $0.owner == nil && $0.source == source && restoredGroups.contains($0.id)
    }

    let matched = candidates.filter { groupRecords.selector(of: $0.id)?.matches(identity) == true }

    return (candidates, matched)
  }

  /// A run from `source` asks to adopt the restored group there. The refusals that come first
  /// throw. Every other outcome is an answer.
  func adoptRestoredGroup(
    connection: UInt64, source: NodeID, stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> AdoptionOutcome {
    guard let authority = controllerAuthority,
      let facts = authority.controllerAdoptionFacts(connection),
      let selector = ControllerSelector.groupSelector(for: facts.identity)
    else { throw Self.undeclaredAdoptionRefusal }

    guard control(of: source).access == .remoteControlled else {
      throw WindowScripting.disconnectedSource
    }

    let owner = GroupOwner(connection: connection)

    if paneArea.tree.groups.contains(where: { $0.owner == owner && $0.source == source }) {
      throw Self.ownsGroupAdoptionRefusal
    }

    if adoptionRequests.request(of: connection) != nil {
      throw ScriptCallError.busy(
        "This program's request to adopt a restored group still waits for your answer.")
    }

    adoptionNotes[connection] = nil

    let (candidates, matched) = matchingGroups(on: source, for: facts.identity)

    guard let target = matched.last else {
      adoptionNotes[connection] = candidates.map { AdoptionNote(group: $0.id, kind: .mismatch) }
      refreshControlMarks()

      return .noneWaiting
    }

    if adoptionBlock(of: target, source: source) != nil {
      adoptionNotes[connection] = [AdoptionNote(group: target.id, kind: .blocked)]
      refreshControlMarks()

      return .cannotAdopt
    }

    let key = denialKey(group: target.id, selector: selector)

    if permissionRequests.isDenied(key) { return .deniedEarlier }

    let windowID = scriptWindowID
    let groupID = target.id

    return await withCheckedContinuation { continuation in
      let filed = adoptionRequests.file(
        window: windowID, group: groupID, source: source, connection: connection,
        selector: selector, facts: facts
      ) { [weak self] decision in
        guard let self else { return continuation.resume(returning: .withdrawn) }

        switch decision {
        case .withdrawn:
          continuation.resume(returning: .withdrawn)

        case .deny:
          permissionRequests.recordDenial(key, subject: facts.name, title: "Adopt a restored group")
          refreshControlMarks()
          continuation.resume(returning: .denied)

        case .allow:
          continuation.resume(
            returning: completeAdoption(
              group: groupID, source: source, connection: connection, facts: facts,
              stillAllowed: stillAllowed))
        }
      }

      if filed == .busy {
        continuation.resume(returning: .withdrawn)
      } else {
        refreshControlMarks()
      }
    }
  }

  /// The user allowed. Everything the request rested on is read again, and any change withdraws it
  /// with nothing adopted or enabled. The request is already out of the list, so the refreshes
  /// below cannot withdraw it halfway.
  private func completeAdoption(
    group id: NodeID, source: NodeID, connection: UInt64, facts: ControllerAdoptionFacts,
    stillAllowed: @MainActor () throws -> Void
  ) -> AdoptionOutcome {
    let owner = GroupOwner(connection: connection)

    guard (try? stillAllowed()) != nil, let authority = controllerAuthority,
      authority.controllerAdoptionFacts(connection) == facts,
      authority.controllers(actingFrom: scriptWindowID, pane: source).contains(connection),
      control(of: source).access == .remoteControlled,
      let group = paneArea.tree.groups.first(where: { $0.id == id }),
      group.owner == nil, group.source == source, restoredGroups.contains(id),
      groupRecords.selector(of: id)?.matches(facts.identity) == true,
      !paneArea.tree.groups.contains(where: { $0.owner == owner && $0.source == source }),
      adoptionBlock(of: group, source: source) == nil,
      paneArea.adopt(id, by: owner)
    else { return .withdrawn }

    restoredGroups.remove(id)
    adoptionNotes[connection] = nil

    let members = group.members.sorted()

    handOverTabs(ofMembers: members, to: owner)

    for member in members where canEnableRemoteControl(member) { enableRemoteControl(member) }

    refreshControlMarks()
    updateCommandPaletteInPlace()

    return .allowed(members.filter { contains(pane: $0) })
  }

  /// Withdraws each waiting request that no longer holds, and says why on the badge when the group
  /// stopped qualifying. It runs with every badge refresh, so a change the user makes to a member
  /// ends the request at that moment.
  func revalidateAdoptions() {
    guard !revalidatingAdoptions else { return }

    revalidatingAdoptions = true
    defer { revalidatingAdoptions = false }

    let windowID = scriptWindowID

    for request in adoptionRequests.requests where request.window == windowID {
      guard let authority = controllerAuthority,
        authority.controllerAdoptionFacts(request.connection) == request.facts,
        authority.controllers(actingFrom: windowID, pane: request.source).contains(
          request.connection),
        control(of: request.source).access == .remoteControlled,
        let group = paneArea.tree.groups.first(where: { $0.id == request.group }),
        group.owner == nil, restoredGroups.contains(group.id)
      else {
        adoptionRequests.withdraw { $0.id == request.id }
        continue
      }

      if adoptionBlock(of: group, source: request.source) != nil {
        adoptionNotes[request.connection] = [AdoptionNote(group: group.id, kind: .blocked)]
        adoptionRequests.withdraw { $0.id == request.id }
      }
    }
  }

  /// A run ended or lost its authority. Its request and its notes go.
  func adoptionRunEnded(_ connection: UInt64) {
    adoptionNotes[connection] = nil
    adoptionRequests.withdraw { $0.connection == connection }
  }

  // MARK: What the user reads

  /// What Allow and Give Group give under each member of the group now: the pane, its mode, and the
  /// tabs. The request row and the Give Group subtitle both read it.
  func adoptionMembers(of group: PaneModel.Group) -> [AdoptionRequestText.Member] {
    group.members.sorted().compactMap { pane -> AdoptionRequestText.Member? in
      guard let applet = paneArea.applet(for: pane) else { return nil }

      let kind =
        appletTypes.first { $0.typeID == applet.typeID }?.displayName ?? applet.typeID
      let passes = (applet as? any ControllerKeyPassing)?.bodyPassesControllerKeys == true
      var member = AdoptionRequestText.Member(
        kind: kind, title: applet.title, mode: "Remote-controlled", passesKeys: passes)

      if applet is any ViewerTabOwning {
        member.tabs = applet.publishedTabs.all.map(\.title)
      } else if let marked = applet as? any GroupMarkedTabOwning {
        member.tabs = marked.markedTabTitles
        member.openCommand = marked.tabOpenCommand
      }

      return member
    }
  }

  /// The text of a waiting request, built from the tree as it is now. Nil once the group is gone.
  func adoptionText(for request: AdoptionRequests.Request) -> String? {
    guard let group = paneArea.tree.groups.first(where: { $0.id == request.group }) else {
      return nil
    }

    let members = adoptionMembers(of: group)
    let outer = matchingGroups(on: request.source, for: request.facts.identity).matched.count - 1

    return AdoptionRequestText.text(
      facts: request.facts, window: window?.title ?? "uniterm", members: members,
      outerGroups: max(0, outer))
  }

  /// The badge lines for a pane: a waiting request, and what a run that was not offered a group
  /// was told. Each shows on the group's members and on its source.
  func adoptionLines(for pane: NodeID) -> [PaneControlMark.AdoptionLine] {
    var lines: [PaneControlMark.AdoptionLine] = []

    func covers(_ group: PaneModel.Group) -> Bool {
      group.members.contains(pane) || group.source == pane
    }

    for request in adoptionRequests.requests where request.window == scriptWindowID {
      guard let group = paneArea.tree.groups.first(where: { $0.id == request.group }),
        covers(group)
      else { continue }

      let name = LaunchApprovalText.escaped(
        controllerName(GroupOwner(connection: request.connection)))

      lines.append(
        PaneControlMark.AdoptionLine(
          kind: .waiting,
          text: "\(name) asks to adopt this group. Answer in Pending Requests."))
    }

    for (connection, notes) in adoptionNotes.sorted(by: { $0.key < $1.key }) {
      guard controllerAuthority?.controllerName(connection) != nil else { continue }

      let name = LaunchApprovalText.escaped(controllerName(GroupOwner(connection: connection)))

      for note in notes {
        guard let group = paneArea.tree.groups.first(where: { $0.id == note.group }),
          group.owner == nil, covers(group)
        else { continue }

        switch note.kind {
        case .blocked:
          guard let reason = adoptionBlock(of: group, source: group.source ?? pane) else {
            continue
          }

          lines.append(
            PaneControlMark.AdoptionLine(
              kind: .blocked, text: "\(name) cannot adopt this group yet. \(reason)"))

        case .mismatch:
          let recorded =
            groupRecords.selector(of: group.id).map { "It belongs to \($0.groupDescription)." }
            ?? "It records no controller."

          lines.append(
            PaneControlMark.AdoptionLine(
              kind: .mismatch,
              text: "\(name) asked to adopt this group and is not its controller. \(recorded) "
                + "Use Give Group to hand it over."))
        }
      }
    }

    return lines
  }
}
