import Foundation

/// How serious a status message is. The level sets its style. Messages carry no priority.
public enum StatusLevel: Int, Sendable, Comparable {
  case info
  case warning
  case error

  public static func < (lhs: StatusLevel, rhs: StatusLevel) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// How a message reaches the user. Every delivery enters the history, or presents a record that
/// is already there.
public enum StatusDelivery: Sendable, Equatable {
  /// A turn on the bar, and the unseen signal of its level.
  case message

  /// The unseen signal of its level, with no turn on the bar. A warning that restore found on a
  /// pane that is on screen arrives this way.
  case attention

  /// The history alone. It raises no signal, makes no sound, and takes no turn.
  case historyOnly
}

/// The ID of a record in the window's history. A caller that recorded an alert keeps it to
/// present that same record later.
public typealias StatusRecordID = UInt64

/// Who posted a message. The bar and the history show it, so an untrusted program cannot pass its
/// text off as uniterm's own.
///
/// The name is a label that may change. Identity lives in `key`. A pane's key is its stable pane
/// ID. The key of an applet is an ID the status center issued to that producer. The key of a
/// script is an ID the center issued to the transport identity it posts as, such as a terminal
/// session. Neither is ever reused. `uniterm` is the host itself.
///
/// A script source's name is what the transport established, and the pane is the pane the
/// transport traced it to, or nil for a source with no pane.
public enum StatusSource: Sendable, Equatable {
  case pane(id: UInt64, name: String)
  case applet(id: UInt64, name: String)
  case script(id: UInt64, name: String, pane: UInt64?)
  case uniterm

  public var label: String {
    switch self {
    case .pane(_, let name): return name
    case .applet(_, let name): return name
    case .script(_, let name, _): return name
    case .uniterm: return "uniterm"
    }
  }

  /// The pane whose close ends this source's waiting lines: the pane itself, or the pane a script
  /// source was traced to. The history filter keys on `paneID` instead, so a script's rows never
  /// join a pane's own.
  public var owningPaneID: UInt64? {
    switch self {
    case .pane(let id, _): return id
    case .script(_, _, let pane): return pane
    case .applet, .uniterm: return nil
    }
  }

  /// True when a pane's title would pass for the host on the bar. The bar shows `label: text`, so a
  /// title that starts with `uniterm` before a separator reads as uniterm speaking.
  ///
  /// The title is compared as it draws. Compatibility decomposition folds width variants and other
  /// look-alike forms, and splits an accented letter from its mark. Case is folded. Combining marks
  /// and default-ignorable code points draw nothing of their own, so they are dropped. A
  /// default-ignorable letter, such as a Hangul filler, draws blank and so separates words, as
  /// whitespace does.
  public static func readsAsHost(_ name: String) -> Bool {
    var drawn = String.UnicodeScalarView()

    for scalar in name.decomposedStringWithCompatibilityMapping.unicodeScalars {
      let properties = scalar.properties

      switch properties.generalCategory {
      case .nonspacingMark, .spacingMark, .enclosingMark, .format:
        continue

      case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
        drawn.append(" ")
        continue

      default:
        break
      }

      if properties.isDefaultIgnorableCodePoint {
        if properties.generalCategory == .otherLetter { drawn.append(" ") }

        continue
      }

      drawn.append(properties.isWhitespace ? " " : scalar)
    }

    let text = String(drawn).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let host = "uniterm"

    guard text.hasPrefix(host) else { return false }

    guard let next = text.dropFirst(host.count).first else { return true }

    return !(next.isLetter || next.isNumber)
  }

  /// The source as the history names it in full. Only the host reads as plain `uniterm`. A pane's
  /// stable ID follows its title, and an applet's or a script source's issued ID follows its name,
  /// so two sources never share a full label. A pane whose title would read as the host shows as
  /// `Pane` and its ID instead.
  public var historyLabel: String {
    switch self {
    case .pane(let id, let name):
      return "\(Self.readsAsHost(name) ? "Pane \(id)" : name) (pane \(id))"

    case .applet(let id, let name):
      return "\(name) (applet \(id))"

    case .script(let id, let name, _):
      return "\(name) (source \(id))"

    case .uniterm:
      return "uniterm"
    }
  }

  /// The pane that posted, or nil for any other source.
  public var paneID: UInt64? {
    guard case .pane(let id, _) = self else { return nil }

    return id
  }

  /// The identity without its label. Coalescing, retention, and filtering compare keys.
  public var key: StatusSourceKey {
    switch self {
    case .pane(let id, _): return .pane(id)
    case .applet(let id, _): return .applet(id)
    case .script(let id, _, _): return .script(id)
    case .uniterm: return .uniterm
    }
  }

  /// The same source with its label cut to `maximumBytes`.
  func boundingLabel(to maximumBytes: Int) -> StatusSource {
    switch self {
    case .pane(let id, let name):
      return .pane(id: id, name: StatusText.bounded(name, maximumBytes: maximumBytes))

    case .applet(let id, let name):
      return .applet(id: id, name: StatusText.bounded(name, maximumBytes: maximumBytes))

    case .script(let id, let name, let pane):
      return .script(
        id: id, name: StatusText.bounded(name, maximumBytes: maximumBytes), pane: pane)

    case .uniterm:
      return self
    }
  }
}

/// A source's identity, apart from its label.
public enum StatusSourceKey: Sendable, Hashable {
  case pane(UInt64)
  case applet(UInt64)
  case script(UInt64)
  case uniterm
}

public struct StatusMessage: Sendable, Equatable, Identifiable {
  public let id: UInt64
  public let level: StatusLevel
  public let source: StatusSource
  public let text: String

  /// Seconds on the queue's clock.
  public let postedAt: TimeInterval

  /// What the message costs to keep: its text, its label, and a fixed share for the record.
  var storageBytes: Int {
    text.utf8.count + source.label.utf8.count + StatusPolicy.recordOverheadBytes
  }
}

/// A message on the bar, with the count of older errors folded into it.
public struct StatusDisplay: Sendable, Equatable {
  public let message: StatusMessage
  public let collapsedErrors: Int
}

/// A pane that has rows in the history. The name is the title the pane had at its newest row.
public struct HistoryPane: Sendable, Equatable, Identifiable {
  public let id: UInt64
  public let name: String
}

/// What retention has dropped. The history shows it as one summary, so a loss is never silent.
///
/// Dropping a record never acknowledges it. The unseen counts carry over until the user
/// acknowledges the summary.
public struct RetentionLoss: Sendable, Equatable {
  public var errors = 0
  public var others = 0
  public var unseenErrors = 0
  public var unseenWarnings = 0

  public init() {}

  public var isEmpty: Bool { errors == 0 && others == 0 }

  public var text: String {
    var parts: [String] = []

    if errors > 0 {
      parts.append(errors == 1 ? "1 error" : "\(errors) errors")
    }

    if others > 0 {
      parts.append(others == 1 ? "1 other message" : "\(others) other messages")
    }

    let dropped = parts.joined(separator: " and ")
    var result = "The history dropped \(dropped) to stay within its limits."

    if unseenErrors > 0 || unseenWarnings > 0 {
      var unseen: [String] = []

      if unseenErrors > 0 {
        unseen.append(unseenErrors == 1 ? "1 unseen error" : "\(unseenErrors) unseen errors")
      }

      if unseenWarnings > 0 {
        unseen.append(
          unseenWarnings == 1 ? "1 unseen warning" : "\(unseenWarnings) unseen warnings")
      }

      result += " It held " + unseen.joined(separator: " and ") + "."
    }

    return result
  }
}

/// The bounds that shape the queue. A caller changes them only in tests.
///
/// The byte limits size each store for its worst case. Real messages run well under 200 bytes, so
/// the count limits bind first. The byte limits stop a source of long text from holding a window's
/// memory. At the limits one window keeps under 400 KiB of history, 64 KiB of waiting messages, and
/// 128 KiB of folded errors.
public struct StatusPolicy: Sendable, Equatable {
  /// A fixed cost added to each record, for the value itself and the indexes that point at it.
  static let recordOverheadBytes = 64

  /// How long a message stays before the next queued one may replace it.
  public var minimumDwell: TimeInterval = 1.5

  /// How long an info or warning message stays once the queue is empty.
  public var idleTimeout: TimeInterval = 5

  /// A source's main budget of bar turns, and how long one turn takes to come back. A short script
  /// gets its burst, and a long run settles to one fresh turn every `budgetRefill` seconds.
  public var budgetTurns = 6
  public var budgetRefill: TimeInterval = 10

  /// A source's error budget, apart from the main one, so a "Failed" after a burst of progress
  /// lines still gets its turn.
  public var errorBudgetTurns = 1
  public var errorBudgetRefill: TimeInterval = 30

  /// How often one kind of line that a program makes uniterm post may reach the bar.
  public var programLineInterval: TimeInterval = 30

  /// The most error records the history keeps.
  public var errorHistoryLimit = 100

  /// The most info and warning records the history keeps.
  public var otherHistoryLimit = 400

  /// The most bytes the error pool keeps. 100 errors of about 1.3 KiB.
  public var errorHistoryBytes = 128 * 1024

  /// The most bytes the info and warning pool keeps. 400 messages of about 650 bytes.
  public var otherHistoryBytes = 256 * 1024

  /// The most bytes of text one message keeps. A longer text is cut with an ellipsis.
  public var maximumTextBytes = 2048

  /// The most bytes a source label keeps.
  public var maximumLabelBytes = 128

  /// The most messages waiting for a turn on the bar, and their bytes. Past either, the backlog
  /// folds at once instead of at the next turn.
  public var pendingLimit = 32
  public var pendingBytes = 64 * 1024

  /// The most errors folded into the one on the bar, and their bytes. Older ones leave the fold
  /// and stay counted. They are still in the history while retention keeps them.
  public var foldedLimit = 100
  public var foldedBytes = 128 * 1024

  /// The most producers the center issues identities to at once. Script sources do not count
  /// against it.
  public var producerLimit = 64

  /// The most script sources the center remembers. A source outlives the connections that post as
  /// it, so this bounds the memory they hold. The least recently used one is forgotten first, and
  /// posts as a new source if it returns.
  public var scriptSourceLimit = 256

  public static let standard = StatusPolicy()

  public init() {}
}
