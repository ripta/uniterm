import AppletKit
import Foundation
import OSLog
import WebKit

/// One site's registration record, as the store reports it. `native` is the store's own record, which
/// removal needs, so a removal names exactly the records it fetched and never a later set.
struct ServiceWorkerRecord: @unchecked Sendable {
  let site: String
  let native: AnyObject?
}

/// What the browser knows of service worker registrations, as a controller's run needs it: which
/// sites hold one at run start, and the removal of the ones a run added.
///
/// A record covers a whole site. A registration a run adds on one host of a site that already had
/// one survives, since the record cannot tell them apart. That is accepted, per the proposal's
/// risks. A test replaces the closures to stand in for a store that finishes when it chooses.
@MainActor
struct ServiceWorkerData {
  /// The records of every site that holds a registration now.
  var fetch: @MainActor () async -> [ServiceWorkerRecord]

  /// Removes exactly the records it is given.
  var remove: @MainActor ([ServiceWorkerRecord]) async -> Void

  func sites() async -> Set<String> {
    Set(await fetch().map(\.site))
  }

  static func live(_ store: WKWebsiteDataStore) -> ServiceWorkerData {
    let types: Set<String> = [WKWebsiteDataTypeServiceWorkerRegistrations]

    return ServiceWorkerData(
      fetch: {
        await store.dataRecords(ofTypes: types).map {
          ServiceWorkerRecord(site: $0.displayName, native: $0)
        }
      },
      remove: { records in
        let natives = records.compactMap { $0.native as? WKWebsiteDataRecord }

        guard !natives.isEmpty else { return }

        await store.removeData(ofTypes: types, for: natives)
      })
  }
}

/// How a run's worker removal ended.
enum WorkerRemoval: Equatable, Sendable {
  /// The run added no registration on a scripted site.
  case nothingAdded

  /// This many records were removed.
  case removed(Int)

  /// The removal did not finish inside its bound, so it is recorded as not done.
  case timedOut
}

/// Settles once. The removal and its timer race, and the first to finish owns the outcome.
@MainActor
private final class RemovalRace {
  private var settled = false

  func settle() -> Bool {
    guard !settled else { return false }

    settled = true

    return true
  }
}

/// The run-start record, per grant. A run's first script or injection waits for it, so the record
/// is always finished before any script can register a worker. Waiting costs no main-thread time,
/// since the fetch is asynchronous and the script starts from its completion.
@MainActor
final class ServiceWorkerLedger {
  /// How long a removal may take before it is recorded as not done. Quit cannot wait for it, and a
  /// store that never answers must not hold a task for the life of the app.
  static let removalBound = 5.0

  private enum Phase {
    case fetching([@MainActor () -> Void])
    case recorded(Set<String>)
  }

  private var phases: [AppletCaller: Phase] = [:]
  private var scriptedHosts: [AppletCaller: Set<String>] = [:]

  /// Whether a run of this grant has begun.
  func hasBegun(_ caller: AppletCaller) -> Bool { phases[caller] != nil }

  /// Runs `start` once the grant's record is done. The first call starts the record.
  func begin(
    _ caller: AppletCaller, data: ServiceWorkerData, then start: @escaping @MainActor () -> Void
  ) {
    switch phases[caller] {
    case .recorded:
      start()

    case .fetching(let waiting):
      phases[caller] = .fetching(waiting + [start])

    case nil:
      phases[caller] = .fetching([start])

      Task { @MainActor [weak self] in
        let before = await data.sites()

        guard let self, case .fetching(let waiting)? = phases[caller] else { return }

        phases[caller] = .recorded(before)

        for start in waiting { start() }
      }
    }
  }

  /// Notes a site a scripted tab showed during the run. The host of every document the tab loads
  /// counts, since a script can send the tab to another site and register a worker there.
  func noteScripted(host: String?, by caller: AppletCaller) {
    guard let host, !host.isEmpty else { return }

    scriptedHosts[caller, default: []].insert(host)
  }

  /// Ends the run's record and removes the records the run added on scripted sites. The store is
  /// read once, and exactly the records read are removed, so a site that registers a worker after
  /// the read is left alone. A run that never began has nothing to remove. A removal that has not
  /// finished after `removalBound` is recorded as timed out.
  func end(
    _ caller: AppletCaller, data: ServiceWorkerData, schedule: @escaping BrowserWaitScheduler,
    finished: @escaping @MainActor (WorkerRemoval) -> Void
  ) {
    let hosts = scriptedHosts.removeValue(forKey: caller) ?? []

    guard case .recorded(let before)? = phases.removeValue(forKey: caller) else { return }

    let race = RemovalRace()
    var stop: (@MainActor () -> Void)?

    let work = Task { @MainActor in
      let now = await data.fetch()
      let added = now.filter { record in
        !before.contains(record.site)
          && hosts.contains { $0 == record.site || $0.hasSuffix("." + record.site) }
      }

      if !added.isEmpty { await data.remove(added) }

      guard !Task.isCancelled, race.settle() else { return }

      stop?()
      finished(added.isEmpty ? .nothingAdded : .removed(added.count))
    }

    stop = schedule(Self.removalBound) {
      guard race.settle() else { return }

      work.cancel()
      finished(.timedOut)
    }
  }

  /// Whether any run has a record that its end would act on.
  var isEmpty: Bool { phases.isEmpty }
}
