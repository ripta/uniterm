import StatusKit

extension ProgramBudgetSource {
  /// The source a window test gives a program's command. A program caller always carries one.
  static let testing = ProgramBudgetSource(
    key: "test-program", name: "test program", window: nil, pane: nil)
}
