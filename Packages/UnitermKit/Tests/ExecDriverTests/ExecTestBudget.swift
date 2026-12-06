import StatusKit

/// The budget source a channel test gives its driver, since a program caller always carries one.
enum ExecTestBudget {
  static let source = ProgramBudgetSource(
    key: "driver-run:1", name: "Driver test", window: nil, pane: nil)
}
