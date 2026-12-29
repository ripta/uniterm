import AppKit
import ControllerPackage
import ControllerTrust
import ScriptHost
import SourceAccess

/// The Controllers & Permissions window. It lists the remembered approvals, each by its version or
/// key selector with the fingerprint and the approved scopes, and the controller runs that are
/// live now, each with how it was approved.
///
/// Revoke on a remembered approval removes it from the policy file, then ends the authority of
/// every live run it admitted, with their waiting work. Revoke on a run ends that run's authority
/// alone and keeps any remembered approval, as the pane badge's Revoke does. Neither undoes what
/// an approved program already did.
@MainActor
public final class ControllersWindowController: NSWindowController {
  enum Row: Equatable {
    case policy(ControllerPolicy)
    case binding(InterpreterBinding)
    case run(ControllerRun)
  }

  private let scriptHost: ScriptHost
  private let tableView = NSTableView()
  private let detail = NSTextField(wrappingLabelWithString: "")
  private let notice = NSTextField(wrappingLabelWithString: "")
  private let unreadable = NSTextField(wrappingLabelWithString: "")
  private let revokeButton = NSButton(title: "Revoke", target: nil, action: nil)
  private var observer: ChangeObservers.Token?
  private var bindingObserver: ChangeObservers.Token?
  private let changeButton = NSButton(title: "Change Interpreter\u{2026}", target: nil, action: nil)
  private var reading: Task<Void, Never>?

  /// A notice a read carried that a later refresh overtook. The store shows a notice once, so the
  /// read that follows finds none. The next shown read holds this one until it is on screen.
  private var overtakenNotice: String?

  private(set) var rows: [Row] = []

  /// The read-scope directories shown, with their links resolved. They are read off the main
  /// thread when a row first shows them, and the detail follows.
  private var resolvedReads: [String: String] = [:]
  private var askedReads: Set<String> = []
  private var readAnswers: [String: FolderResolution] = [:]

  /// The directories shown that the last look could not check. The next refresh looks again.
  private var uncheckedReads: Set<String> = []

  /// The protected places with the home folder's links resolved, looked up the first time a row
  /// shows an input folder.
  private var protectedLocations = ProtectedLocations.current
  private var askedProtected = false
  private var homeUnchecked = false

  public init(scriptHost: ScriptHost) {
    self.scriptHost = scriptHost

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)

    window.title = "Controllers & Permissions"
    window.identifier = NSUserInterfaceItemIdentifier("controllers-window")
    window.setAccessibilityIdentifier("controllers-window")
    window.isReleasedWhenClosed = false
    window.isRestorable = false

    super.init(window: window)

    buildContent()
    observer = scriptHost.changes.add { [weak self] in self?.refresh() }
    bindingObserver = scriptHost.interpreterBindings.changes.add { [weak self] in self?.refresh() }
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func present() {
    NSApp.activate()
    refresh()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }

  public override func showWindow(_ sender: Any?) {
    super.showWindow(sender)

    if let window { VisibleFrameFit.fit(window) }
  }

  private func buildContent() {
    guard let contentView = window?.contentView else { return }

    let heading = NSTextField(
      labelWithString:
        "Remembered controller, script file, and driver approvals, interpreter bindings, and the "
        + "runs live now:"
    )

    heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)

    for (identifier, title, width) in [
      ("controller", "Controller", 260.0), ("selector", "Approved As", 200.0),
      ("scopes", "Powers", 220.0),
    ] {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))

      column.title = title
      column.width = width
      tableView.addTableColumn(column)
    }

    tableView.dataSource = self
    tableView.delegate = self
    tableView.usesAlternatingRowBackgroundColors = true
    tableView.setAccessibilityIdentifier("controllers-table")

    let scrollView = NSScrollView()

    scrollView.documentView = tableView
    scrollView.hasVerticalScroller = true

    detail.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    detail.isSelectable = true
    detail.setAccessibilityIdentifier("controllers-detail")
    notice.textColor = .secondaryLabelColor
    notice.setAccessibilityIdentifier("controllers-notice")
    unreadable.textColor = .secondaryLabelColor
    unreadable.isHidden = true
    unreadable.setAccessibilityIdentifier("controllers-unreadable")

    revokeButton.target = self
    revokeButton.action = #selector(revokePressed)
    revokeButton.setAccessibilityIdentifier("controllers-revoke")

    changeButton.target = self
    changeButton.action = #selector(changePressed)
    changeButton.setAccessibilityIdentifier("controllers-change-interpreter")
    changeButton.isEnabled = false

    let detailScroll = NSScrollView()
    let preferredDetailHeight = detailScroll.heightAnchor.constraint(equalToConstant: 120)

    preferredDetailHeight.priority = .defaultHigh

    detailScroll.documentView = detail
    detailScroll.hasVerticalScroller = true
    detailScroll.drawsBackground = false
    detail.translatesAutoresizingMaskIntoConstraints = false

    for view in [heading, scrollView, unreadable, detailScroll, notice, changeButton, revokeButton]
    {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }

    NSLayoutConstraint.activate([
      heading.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
      heading.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      heading.trailingAnchor.constraint(
        lessThanOrEqualTo: contentView.trailingAnchor, constant: -20),

      scrollView.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 12),
      scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      scrollView.bottomAnchor.constraint(equalTo: unreadable.topAnchor, constant: -8),

      unreadable.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      unreadable.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      unreadable.bottomAnchor.constraint(equalTo: detailScroll.topAnchor, constant: -12),

      detail.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
      detail.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
      detail.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor),

      detailScroll.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      detailScroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      detailScroll.bottomAnchor.constraint(equalTo: notice.topAnchor, constant: -8),
      detailScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
      preferredDetailHeight,

      notice.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      notice.trailingAnchor.constraint(equalTo: changeButton.leadingAnchor, constant: -12),

      changeButton.trailingAnchor.constraint(equalTo: revokeButton.leadingAnchor, constant: -8),
      changeButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
      notice.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),

      revokeButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      revokeButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
    ])
  }

  /// Reads the policy file off the main actor, then lists it with the live runs. A read that a
  /// later one overtakes is dropped.
  func refresh() {
    reading?.cancel()
    reading = Task { @MainActor [weak self] in
      guard let self else { return }

      let bindings = await scriptHost.interpreterBindings.all()
      let state = await scriptHost.rememberedTrust()

      guard !Task.isCancelled else {
        overtakenNotice = overtakenNotice ?? state.notice

        return
      }

      let text = [overtakenNotice, state.notice, bindings.notice].compactMap { $0 }.joined(
        separator: " ")

      overtakenNotice = nil
      show(
        policies: state.policies, bindings: bindings.bindings,
        notice: text.isEmpty ? nil : text, unreadable: state.unreadable,
        unreadableBindings: bindings.unreadable)
    }
  }

  /// Waits for the read in progress, so a test sees what the window shows.
  func settle() async {
    await reading?.value
  }

  /// The selection follows the row the user chose, a policy by its selector and a run by its
  /// connection, since rows come and go and a run's row changes as its powers do. When that row
  /// is gone, nothing is selected, so Revoke never acts on a row the user did not choose.
  private func show(
    policies: [ControllerPolicy], bindings: [InterpreterBinding], notice text: String?,
    unreadable count: Int, unreadableBindings: Int
  ) {
    let selected =
      rows.indices.contains(tableView.selectedRow) ? identity(at: tableView.selectedRow) : nil

    rows =
      policies.sorted {
        Self.order($0).lexicographicallyPrecedes(Self.order($1))
      }
      .map(Row.policy)
      + bindings.sorted { Self.order($0).lexicographicallyPrecedes(Self.order($1)) }.map(
        Row.binding) + scriptHost.allControllerRuns().map(Row.run)
    notice.stringValue = text ?? ""
    unreadable.stringValue = [
      Self.unreadableText(count), Self.unreadableBindingsText(unreadableBindings),
    ].filter { !$0.isEmpty }.joined(separator: " ")
    unreadable.isHidden = unreadable.stringValue.isEmpty
    tableView.reloadData()

    if let selected, let index = index(of: selected) {
      tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    } else {
      tableView.deselectAll(nil)
    }

    updateDetail()
    resolveReads()
  }

  /// Looks up every read-scope directory a row shows that was not looked up yet. The detail is
  /// drawn again when the answer arrives.
  private func resolveReads() {
    var wanted: Set<String> = []

    for row in rows {
      let permissions: Set<ControllerPermission>

      switch row {
      case .policy(let policy): permissions = policy.scopes
      case .binding: permissions = []
      case .run(let run): permissions = run.scopes
      }

      wanted.formUnion(permissions.flatMap(\.linkedFolders))
    }

    resolveProtectedLocations()

    // A link can move between two looks, so each refresh asks again. A folder whose look is still
    // out is not asked twice.
    let fresh = wanted.subtracting(askedReads)

    guard !fresh.isEmpty else { return }

    askedReads.formUnion(fresh)

    let resolve = scriptHost.linkResolver

    // Each folder has its own look, so one on a drive that does not answer holds up no other.
    for folder in fresh {
      Task { @MainActor [weak self] in
        let found = await resolve(folder)

        guard let self else { return }

        askedReads.remove(folder)

        if found.isUnchecked {
          uncheckedReads.insert(folder)
          readAnswers[folder] = nil
        } else {
          uncheckedReads.remove(folder)
          resolvedReads[folder] = found.realPath
          readAnswers[folder] = found
        }

        updateDetail()
      }
    }
  }

  private func resolveProtectedLocations() {
    let shown = rows.contains { row in
      switch row {
      case .policy(let policy): return policy.scopes.contains { $0.isInputFolder }
      case .binding: return false
      case .run(let run): return run.scopes.contains { $0.isInputFolder }
      }
    }

    guard !askedProtected, shown else { return }

    askedProtected = true

    let resolve = scriptHost.folderResolver

    Task { @MainActor [weak self] in
      let found = await ProtectedLocations.current.looked(using: resolve)

      guard let self else { return }

      homeUnchecked = found == nil

      if let found {
        protectedLocations = found
      } else {
        askedProtected = false
      }

      updateDetail()
    }
  }

  /// The lines under a row's detail for what could not be checked, since a protected place that a
  /// folder leads into is then not named.
  static func uncheckedLines(
    of row: Row, directories: Set<String>, homeUnchecked: Bool
  ) -> [String] {
    let permissions: Set<ControllerPermission>

    switch row {
    case .policy(let policy): permissions = policy.scopes
    case .binding: permissions = []
    case .run(let run): permissions = run.scopes
    }

    var shown: [String] = []

    for case .pathRead(let scope) in permissions.map(\.kind) {
      shown += scope.directories.filter { directories.contains($0) }
    }

    var lines = shown.sorted().map { folder in
      "\(LaunchApprovalText.escaped(folder)) could not be checked, so a protected place it leads "
        + "into is not named."
    }

    let started = permissions.flatMap(\.linkedFolders).filter {
      directories.contains($0) && !shown.contains($0)
    }

    lines += Set(started).sorted().map { folder in
      "\(LaunchApprovalText.escaped(folder)) could not be checked, so whether it leads through a "
        + "link is not shown."
    }

    if homeUnchecked, permissions.contains(where: { $0.isInputFolder }) {
      lines.append(
        "Your home folder could not be checked, so not every protected place may be named.")
    }

    return lines
  }

  /// A policy is chosen by what it holds, with its place among identical ones, so two approvals
  /// for one selector are two rows and the selection never moves from one to the other.
  private enum RowIdentity: Equatable {
    case policy(ControllerPolicy, occurrence: Int)
    case binding(InterpreterBindingKey)
    case run(UInt64)
  }

  private func identity(at index: Int) -> RowIdentity {
    switch rows[index] {
    case .policy(let policy):
      return .policy(policy, occurrence: rows[..<index].filter { $0 == rows[index] }.count)

    case .binding(let binding): return .binding(binding.key)
    case .run(let run): return .run(run.connection)
    }
  }

  private func index(of identity: RowIdentity) -> Int? {
    switch identity {
    case .run(let connection):
      return rows.firstIndex {
        if case .run(let run) = $0 { return run.connection == connection }
        return false
      }

    case .binding(let key):
      return rows.firstIndex {
        if case .binding(let binding) = $0 { return binding.key == key }
        return false
      }

    case .policy(let policy, let occurrence):
      return rows.indices.filter { rows[$0] == .policy(policy) }.dropFirst(occurrence).first
    }
  }

  private static func order(_ binding: InterpreterBinding) -> [String] {
    [binding.key.packageID, binding.key.command, binding.key.keyFingerprint ?? "", binding.path]
  }

  /// The order of the policy rows. Every field takes part, so two approvals for one selector keep
  /// their places from one refresh to the next.
  private static func order(_ policy: ControllerPolicy) -> [String] {
    [
      policy.selector.controllerID, programKey(policy), policy.approved, policy.selector.kindName,
      policy.selector.value, policy.selector.artifact.rawValue, policy.name,
      policy.versionOf ?? "", policy.scopes.sorted().map(\.kindName).joined(separator: ","),
    ]
  }

  /// What makes two entries one program shown in two roles: a key together with an ID. A version
  /// entry names no key, so it groups with nothing but itself.
  static func programKey(_ policy: ControllerPolicy) -> String {
    switch policy.selector {
    case .identity(_, let key), .driverIdentity(_, let key), .fileIdentity(_, let key): return key
    case .version, .driverVersion, .fileVersion: return ""
    }
  }

  /// The entries of other roles that share the policy's ID and key, so the window can say that
  /// revoking one leaves the others.
  static func siblings(of policy: ControllerPolicy, in rows: [Row]) -> [ControllerPolicy] {
    let key = programKey(policy)

    guard !key.isEmpty else { return [] }

    return rows.compactMap { row in
      guard case .policy(let other) = row, other.selector.artifact != policy.selector.artifact,
        other.selector.controllerID == policy.selector.controllerID, programKey(other) == key
      else { return nil }

      return other
    }
  }

  static func roleName(_ artifact: ControllerArtifact) -> String {
    switch artifact {
    case .package: return "controller"
    case .driver: return "driver"
    case .file: return "script file"
    }
  }

  /// The line under the approvals when this build cannot read some. It says what the count means
  /// for this build and never says who wrote them, since a damaged entry reads the same.
  static func unreadableText(_ count: Int) -> String {
    guard count > 0 else { return "" }

    let subject = count == 1 ? "1 approval" : "\(count) approvals"
    let those = count == 1 ? "it does" : "they do"

    return "This uniterm cannot read \(subject) in its policy file, so \(those) not apply here. "
      + "A newer uniterm may read \(count == 1 ? "it" : "them"). The file keeps "
      + "\(count == 1 ? "it" : "them") as written."
  }

  /// The line under the approvals when this build cannot read some interpreter bindings.
  static func unreadableBindingsText(_ count: Int) -> String {
    guard count > 0 else { return "" }

    let subject = count == 1 ? "1 interpreter binding" : "\(count) interpreter bindings"

    return "This uniterm cannot read \(subject), so it does not apply here. The file keeps "
      + "\(count == 1 ? "it" : "them") as written."
  }

  private var selectedRow: Row? {
    let index = tableView.selectedRow

    return rows.indices.contains(index) ? rows[index] : nil
  }

  private func updateDetail() {
    revokeButton.isEnabled = selectedRow != nil

    if case .binding = selectedRow {
      changeButton.isEnabled = true
      revokeButton.title = "Remove Binding"
    } else {
      changeButton.isEnabled = false
      revokeButton.title = "Revoke"
    }

    detail.stringValue =
      selectedRow.map { row in
        var sharing = 1

        if case .policy(let policy) = row {
          sharing =
            rows.filter {
              if case .policy(let other) = $0 { return other.selector == policy.selector }

              return false
            }.count
        }

        var siblings: [ControllerPolicy] = []

        if case .policy(let policy) = row { siblings = Self.siblings(of: policy, in: rows) }

        let described = Self.describe(
          row, resolved: resolvedReads, found: readAnswers, sharing: sharing,
          protected: protectedLocations, siblings: siblings)
        let unchecked = Self.uncheckedLines(
          of: row, directories: uncheckedReads, homeUnchecked: homeUnchecked)

        return ([described] + unchecked).joined(separator: "\n")
      } ?? ""
  }

  /// A binding's key as the table shows it: the command, and the signing key or none.
  static func bindingKeyText(_ key: InterpreterBindingKey) -> String {
    let signer = key.keyFingerprint.map { "key \($0.prefix(16))\u{2026}" } ?? "unsigned"

    return "Command \(LaunchApprovalText.escaped(key.command)), \(signer)"
  }

  static func selectorText(_ selector: ControllerSelector) -> String {
    switch selector {
    case .version(_, let version): return "Version \(version.prefix(16))\u{2026}"
    case .identity(_, let fingerprint): return "Key \(fingerprint.prefix(16))\u{2026}"
    case .fileVersion(let version): return "File version \(version.prefix(16))\u{2026}"
    case .fileIdentity(_, let fingerprint): return "File key \(fingerprint.prefix(16))\u{2026}"
    case .driverVersion(_, let version): return "Driver version \(version.prefix(16))\u{2026}"
    case .driverIdentity(_, let fingerprint):
      return "Driver key \(fingerprint.prefix(16))\u{2026}"
    }
  }

  /// A policy's name with what it names: a controller's ID, a signed file's ID, or "script file"
  /// for an unsigned file, which has no ID.
  ///
  /// A driver entry always names its role. Another entry names it when a sibling of another role
  /// shares its ID and key, so the two read as one program in two roles.
  static func subjectText(_ policy: ControllerPolicy, sibling: Bool = false) -> String {
    let id =
      policy.selector.controllerID.isEmpty ? "script file" : policy.selector.controllerID

    let role =
      policy.selector.artifact == .driver || sibling
      ? ", \(roleName(policy.selector.artifact))" : ""

    return "\(LaunchApprovalText.escaped(policy.name)) (\(id)\(role))"
  }

  /// `sharing` is how many approvals the window lists for the row's selector. Revoke removes them
  /// all, and the detail says so.
  static func describe(
    _ row: Row, resolved: [String: String] = [:], found: [String: FolderResolution] = [:],
    sharing: Int = 1, protected: ProtectedLocations = .current, siblings: [ControllerPolicy] = []
  ) -> String {
    switch row {
    case .policy(let policy):
      let selector: String

      switch policy.selector {
      case .version(let id, let version):
        selector = "Trusted version of \(id)\nVersion: \(version)"

      case .identity(let id, let fingerprint):
        selector =
          "Trusted identity: \(id), every version this key signs\nKey fingerprint: \(fingerprint)"

      case .fileVersion(let version):
        selector = "Trusted version of a script file\nVersion: \(version)"

      case .fileIdentity(let id, let fingerprint):
        selector =
          "Trusted identity of a script file: \(id), every version this key signs\n"
          + "Key fingerprint: \(fingerprint)"

      case .driverVersion(let id, let version):
        selector = "Trusted version of the driver \(id)\nVersion: \(version)"

      case .driverIdentity(let id, let fingerprint):
        selector =
          "Trusted identity of the driver \(id), every version this key signs\n"
          + "Key fingerprint: \(fingerprint)"
      }

      var lines = [selector, "Approved: \(policy.approved)"]

      if policy.coversExternal {
        lines.append(
          "Also covers runs started outside a tab: "
            + policy.externalScopes.sorted().map(\.kindName).joined(separator: ", "))
      }

      if let versionOf = policy.versionOf {
        lines.append("A version of: \(LaunchApprovalText.escaped(versionOf))")
      }

      if sharing > 1 {
        lines.append(
          "\(sharing) approvals in the list name this selector. Revoke removes all \(sharing).")
      }

      for sibling in siblings {
        lines.append(
          "The same program also has a \(roleName(sibling.selector.artifact)) approval with this "
            + "key. It is a separate entry. Revoke removes this one only.")
      }

      lines.append("Powers:")

      return
        (lines
        + policy.scopes.sorted().flatMap {
          ControllerReviewText.permissionLines(
            for: $0, prefix: "  ", resolved: resolved, protected: protected)
            + ControllerReviewText.linkLines(of: $0, found: found, indent: "    ")
        })
        .joined(separator: "\n")

    case .binding(let binding):
      return [
        "The interpreter you chose for the driver package \(binding.key.packageID)",
        "Command: \(LaunchApprovalText.escaped(binding.key.command))",
        binding.key.keyFingerprint.map { "Signing key: \($0)" } ?? "Unsigned package",
        "Interpreter: \(LaunchApprovalText.escaped(binding.path))",
        "It runs only a verified copy of this package's script. Every launch shows this path. It "
          + "grants no power and survives a new version and a revoked approval.",
        "Change Interpreter edits this binding alone. Remove Binding asks for a path again at the "
          + "next launch. Neither touches another package's binding, even one with the same ID.",
      ].joined(separator: "\n")

    case .run(let run):
      let key = run.identity.keyFingerprint.map { "Key fingerprint: \($0)" } ?? "Unsigned"

      let head =
        run.isDirectClient
        ? [
          "Live program \(LaunchApprovalText.escaped(run.name)), which talks to uniterm directly, "
            + "process \(run.pid)",
          "Executable code: \(run.identity.version)", "Never trusted: nothing verifies its code",
          run.approval.displayText, "Powers it asked for:",
        ]
        : [
          "Live run of \(LaunchApprovalText.escaped(run.name)) (\(run.identity.controllerID)), "
            + "process \(run.pid)",
          "Version: \(run.identity.version)", key, run.approval.displayText, "Powers it asked for:",
        ]

      return
        (head
        + run.scopes.sorted().flatMap {
          ControllerReviewText.permissionLines(
            for: $0, prefix: "  ", suffix: run.standing.contains($0) ? "" : ", asks each time",
            resolved: resolved, protected: protected)
            + ControllerReviewText.linkLines(of: $0, found: found, indent: "    ")
        }).joined(separator: "\n")
    }
  }

  private func present(_ text: String, title: String) {
    guard let window else { return }

    let alert = NSAlert()

    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = text
    alert.addButton(withTitle: "OK")
    alert.beginSheetModal(for: window) { _ in }
  }

  /// Sets the one binding's path. Every other binding stays as it was. The path must be plain and
  /// absolute. Returns why it could not, for the user.
  @discardableResult
  func changeBinding(_ binding: InterpreterBinding, to path: String) async -> String? {
    let failure = await scriptHost.interpreterBindings.bind(binding.key, to: path)

    refresh()
    await settle()

    return failure
  }

  @objc private func changePressed() {
    guard case .binding(let binding) = selectedRow, let window else { return }

    let field = NSTextField(string: binding.path)

    field.frame = NSRect(x: 0, y: 0, width: 360, height: 22)
    field.setAccessibilityIdentifier("controllers-interpreter-path")

    let alert = NSAlert()

    alert.messageText = "Interpreter for \(binding.key.packageID)"
    alert.informativeText =
      "The absolute path of \(binding.key.command). It applies to this package alone."
    alert.accessoryView = field
    alert.addButton(withTitle: "Change")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn else { return }

      let path = field.stringValue

      Task { @MainActor [weak self] in
        if let failure = await self?.changeBinding(binding, to: path) {
          self?.present(failure, title: "The interpreter was not changed")
        }
      }
    }
  }

  @objc private func revokePressed() {
    guard let row = selectedRow else { return }

    Task { @MainActor [weak self] in
      guard let self else { return }

      await revoke(row)
    }
  }

  /// Revokes what a row shows. A remembered approval also ends the runs it admitted.
  func revoke(_ row: Row) async {
    switch row {
    case .policy(let policy):
      if let failure = await scriptHost.forgetPolicy(policy.selector), let window {
        let alert = NSAlert()

        alert.alertStyle = .warning
        alert.messageText = "The approval was not removed"
        alert.informativeText = failure
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window) { _ in }
      }

    case .binding(let binding):
      if let failure = await scriptHost.interpreterBindings.remove(binding.key) {
        present(failure, title: "The interpreter binding was not removed")
      }

    case .run(let run):
      scriptHost.revokeControllers([run.connection])
    }

    refresh()
    await settle()
  }
}

extension ControllersWindowController: NSTableViewDataSource, NSTableViewDelegate {
  public func numberOfRows(in tableView: NSTableView) -> Int {
    rows.count
  }

  public func tableView(
    _ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int
  ) -> Any? {
    guard rows.indices.contains(row) else { return nil }

    switch (rows[row], tableColumn?.identifier.rawValue) {
    case (.policy(let policy), "controller"):
      return Self.subjectText(policy, sibling: !Self.siblings(of: policy, in: rows).isEmpty)
    case (.policy(let policy), "selector"): return Self.selectorText(policy.selector)
    case (.policy(let policy), "scopes"):
      return policy.scopes.sorted().map(\.kindName).joined(separator: ", ")
    case (.binding(let binding), "controller"):
      return "\(binding.key.packageID) (interpreter)"
    case (.binding(let binding), "selector"): return Self.bindingKeyText(binding.key)
    case (.binding(let binding), "scopes"): return LaunchApprovalText.escaped(binding.path)
    case (.run(let run), "controller"):
      return "\(LaunchApprovalText.escaped(run.name)) (\(run.identity.controllerID))"
    case (.run(let run), "selector"): return "Live run, PID \(run.pid): \(run.approval.displayText)"
    case (.run(let run), "scopes"):
      return run.scopes.sorted().map(\.kindName).joined(separator: ", ")
    default: return nil
    }
  }

  public func tableViewSelectionDidChange(_ notification: Notification) {
    updateDetail()
  }
}
