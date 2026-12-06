import AppletKit
import ControllerPackage
import PaneModel
import QuestionForm
import ScriptHost
import ScriptWire
import StatusKit

@testable import WindowKit

extension ProgramBudgetSource {
  /// The source a window test gives a program's command. A program caller always carries one.
  static let testing = ProgramBudgetSource(
    key: "test-program", name: "test program", window: nil, pane: nil)
}

/// The calls below spend from one shared source, for the tests whose subject is not the budget. A
/// test of the budget passes its own source to the real call.
extension WindowScripting {
  func openPane(
    kind: String, beside: ScriptTarget, axis: ScriptAxis?, directory: String?,
    access: ScriptPaneAccess, caller: ScriptCaller,
    stillAllowed: @MainActor () throws -> Void = {},
    windowOpened: @MainActor (UInt64) -> Void = { _ in }
  ) async throws -> ScriptValue {
    try await openPane(
      kind: kind, beside: beside, axis: axis, directory: directory, access: access,
      caller: caller, budget: .testing, stillAllowed: stillAllowed, windowOpened: windowOpened)
  }

  func openTab(
    pane target: ScriptTarget, directory: String?, caller: ScriptCaller,
    stillAllowed: @MainActor () throws -> Void = {}
  ) async throws -> ScriptValue {
    try await openTab(
      pane: target, directory: directory, caller: caller, budget: .testing,
      stillAllowed: stillAllowed)
  }

  func openWindow(
    layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try await openWindow(
      layout: layout, caller: caller, powers: powers, budget: .testing, stillAllowed: stillAllowed)
  }

  func placeWindow(
    caller: ScriptCaller, stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try await placeWindow(caller: caller, budget: .testing, stillAllowed: stillAllowed)
  }

  func requestLayout(
    anchor target: ScriptTarget, layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission> = { [] },
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try await requestLayout(
      anchor: target, layout: layout, caller: caller, powers: powers, budget: .testing,
      stillAllowed: stillAllowed)
  }

  func setPaneZoom(
    _ zoom: Bool, target: ScriptTarget, caller: ScriptCaller
  ) throws -> ScriptValue {
    try setPaneZoom(zoom, target: target, caller: caller, budget: .testing)
  }

  func openForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) throws -> ScriptValue {
    try openForm(
      spec, requester: requester, caller: caller, payment: .turn(.testing), resolved: resolved)
  }

  func openFirstForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller,
    stillAllowed: @MainActor () throws -> Void, windowOpened: @MainActor (UInt64) -> Void,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) async throws -> ScriptValue {
    try await openFirstForm(
      spec, requester: requester, caller: caller, payment: .turn(.testing),
      stillAllowed: stillAllowed, windowOpened: windowOpened, resolved: resolved)
  }
}

extension MainWindowController {
  func requestLayout(
    _ request: LayoutRequest, anchor: NodeID, owner: GroupOwner,
    authorize: @MainActor () throws -> Void,
    directoryExists: @escaping @Sendable (String) -> Bool
  ) async throws -> [NodeID] {
    try await requestLayout(
      request, anchor: anchor, owner: owner, budget: .testing, authorize: authorize,
      directoryExists: directoryExists)
  }
}
