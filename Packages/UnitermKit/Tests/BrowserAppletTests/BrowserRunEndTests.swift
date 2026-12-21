import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// What a run leaves in its tabs, and the cleanup its end does, against a real browser. Each test
/// waits on a real web view, since only WebKit holds a page's listeners, its back-forward cache,
/// its dialogs, and its service workers. A rebuild is only provable by what the new page no longer
/// has. The marker's drawing is the UI tests' job, and the window's menu is proved in
/// `ControllerTabMenuTests`.
@MainActor
final class BrowserRunEndTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/form":
      return Pages.page(
        "Form", "<form method=post action=/result><input id=a value=draft></form>")

    case "/result":
      return Pages.page("Posted")

    case "/sw.js", "/sw2.js":
      return FixtureServer.Response(
        status: 200, headers: [("Content-Type", "text/javascript")],
        body: Data("self.addEventListener('fetch', function () {});".utf8))

    case "/cached-a", "/cached-b":
      return FixtureServer.Response(
        status: 200,
        headers: [("Content-Type", "text/html"), ("Cache-Control", "max-age=3600")],
        body: Data("<title>\(request.path.uppercased())</title><input id=a value=draft>".utf8))

    case "/input":
      return Pages.page("Input", "<input id=a value=draft>")

    case "/popup-source":
      return Pages.page("Source")

    case "/popup":
      return Pages.page("Popup")

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private func make(
    services: BrowserServices = .testing(), dataStore: WKWebsiteDataStore = .nonPersistent(),
    hosting: BrowserHarness.Hosting = .window
  ) async throws -> BrowserHarness {
    try await BrowserHarness.make(
      services: services, dataStore: dataStore, hosting: hosting, handler: Self.pages)
  }

  private func opened(_ driver: ControllerDriver, _ path: String, titled title: String) async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page titled \(title) loads") {
      tab.pageTitle == title && !tab.isLoading
    }

    return (reference, tab)
  }

  private func script(
    _ driver: ControllerDriver, _ source: String, on tab: String, world: String = "page"
  ) async throws {
    let handle = try driver.run(source, on: tab, world: world)
    let outcome = try await driver.outcome(of: handle, on: tab)

    guard case .text = outcome else { return XCTFail("the script failed: \(outcome)") }
  }

  private func type(_ text: String, into tab: BrowserTab, in harness: BrowserHarness) async {
    await harness.run(
      "var e = document.getElementById('a'); e.focus(); e.select();")
    (tab.webView as? any NSTextInputClient)?.insertText(
      text, replacementRange: NSRange(location: NSNotFound, length: 0))
    await harness.host.until("the tab holds unsent input") { tab.hasUnsentInput }
  }

  private func marked(_ harness: BrowserHarness, _ tab: BrowserTab) -> AppletMarker? {
    harness.applet.publishedTabs.all.first { $0.id == tab.id }?.markers[.runEnded]
  }

  // MARK: Rebuild

  /// Catches a run that leaves its code in a tab. A page-world script registers a timer and an
  /// injection is installed. At run end the tab's web view is replaced, the fresh page has neither,
  /// the injections are gone from the list, and the new view loads the current entry anew.
  func testRunEndRebuildsAScriptedTabWithNoInjectionsAndNoPageCode() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    _ = driver.send(
      "inject-script",
      ["source": .string("window.inj = 1"), "at": .string("start"), "frames": .string("main")],
      on: reference)
    try await script(
      driver, "window.listener = setInterval(function () {}, 1000); return 1", on: reference)

    let old = tab.webView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(tab.scripts.injections.isEmpty)

    await harness.host.until("the rebuilt tab loads again") {
      tab.pageTitle == "A" && !tab.isLoading && tab.webView !== old
    }

    let state = await harness.run("[typeof window.listener, typeof window.inj]")

    XCTAssertEqual(state as? [String], ["undefined", "undefined"])
    XCTAssertEqual(tab.scripts.installedSources.count, 6, "uniterm's own scripts only")
    XCTAssertNil(marked(harness, tab))
  }

  /// Catches a rebuild of a tab no script touched, which would cost the user a page for nothing.
  func testATabNoScriptTouchedIsNotRebuilt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (_, tab) = try await opened(driver, "/a", titled: "A")
    let view = tab.webView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(tab.webView === view)
  }

  /// Catches a rebuild that loses text the user or the controller typed. A tab holding unsent input
  /// is spared and shows the marker with its rebuild action, and the page stays as it is.
  func testATabHoldingUnsentInputIsSparedAndKeepsItsMarker() async throws {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/input", titled: "Input")

    try await script(driver, "window.alive = 1; return 1", on: reference)
    await type("typed", into: tab, in: harness)

    let view = tab.webView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(tab.webView === view, "a tab with unsent input was rebuilt")

    let marker = try XCTUnwrap(marked(harness, tab))

    XCTAssertEqual(marker.actions, [.rebuildTab])

    let alive = await harness.run("window.alive")

    XCTAssertEqual(alive as? Int, 1)
  }

  /// Catches a rebuild that resends a form, or asks about one. A post-result page is spared whoever
  /// caused the post, with no question, and the server sees the one post and no second.
  func testAPostResultPageIsSparedNeverResentAndKeepsItsMarker() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/form", titled: "Form")

    try await script(
      driver, "setTimeout(function () { document.forms[0].submit() }, 0); return 1", on: reference)
    await harness.host.until("the post result shows") {
      tab.pageTitle == "Posted" && !tab.isLoading
    }

    let view = tab.webView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(tab.webView === view)
    XCTAssertEqual(harness.count("POST", "/result"), 1)
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty, "the rebuild asked")
    XCTAssertNotNil(marked(harness, tab))
  }

  /// Catches a marker that clears on a same-document navigation, or one that does not come back
  /// with the scripted page from the back-forward cache. The marker follows the scripted document.
  func testTheMarkerSurvivesASameDocumentNavigationAndReturnsWithTheCachedScriptedPage()
    async throws
  {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/cached-a", titled: "/CACHED-A")

    try await script(driver, "window.alive = 1; return 1", on: reference)
    await type("typed", into: tab, in: harness)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertNotNil(marked(harness, tab))

    await harness.run("history.pushState({}, '', '/cached-a?x=1')")

    XCTAssertNotNil(marked(harness, tab), "a same-document navigation cleared the marker")

    harness.applet.submit(address: harness.server.url("/cached-b").absoluteString)
    await harness.host.until("the second page loads") {
      tab.pageTitle == "/CACHED-B" && !tab.isLoading
    }

    XCTAssertNil(marked(harness, tab), "the marker shows on a page the run never scripted")

    harness.applet.goBack()
    await harness.host.until("the scripted page returns") {
      tab.pageTitle == "/CACHED-A" && !tab.isLoading
    }
    await harness.eventually("the marker returns with the page") {
      self.marked(harness, tab) != nil
    }
  }

  /// Catches a scripted page in the back-forward cache that outlives the rebuild. Without a run end,
  /// Back restores the scripted page with its code alive, which proves the page cache applies here.
  /// After a rebuild, Back loads the page anew.
  func testAScriptedPageInTheBackForwardCacheIsGoneAfterTheRebuild() async throws {
    var alive: [Bool] = []

    for ending in [false, true] {
      let harness = try await make()
      let driver = ControllerDriver(harness)
      let (reference, tab) = try await opened(driver, "/cached-a", titled: "/CACHED-A")

      try await script(driver, "window.alive = 1; return 1", on: reference)

      _ = driver.send(
        "navigate", ["url": .string(harness.server.url("/cached-b").absoluteString)], on: reference)
      await harness.host.until("the second page loads") {
        tab.pageTitle == "/CACHED-B" && !tab.isLoading
      }

      if ending {
        harness.applet.grantDidEnd(driver.grant)

        await harness.host.until("the rebuilt tab loads") {
          tab.pageTitle == "/CACHED-B" && !tab.isLoading
        }
      }

      harness.applet.goBack()
      await harness.host.until("the first page returns") {
        tab.pageTitle == "/CACHED-A" && !tab.isLoading
      }

      alive.append((await harness.run("window.alive === 1") as? Bool) ?? false)
      harness.stop()
    }

    XCTAssertEqual(alive, [true, false])
  }

  // MARK: Dialogs

  /// Catches a rebuild that does not wait for a dialog, or lets the page resume on its answer. The
  /// tab shows the marker meanwhile, the user's answer rebuilds it, and the page's next request, which
  /// it makes after the dialog, never reaches the server.
  func testARebuildWaitsOnlyForAnOpenDialogAndThePageNeverResumes() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let start = try driver.events(on: reference, after: 0).cursor

    _ = try driver.run(
      "confirm('hold'); await fetch('/after-confirm'); return 1", on: reference, world: "page")
    _ = try await driver.waitFor("dialog-opened", on: reference, after: start)

    let view = tab.webView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(tab.webView === view, "the rebuild did not wait")
    XCTAssertNotNil(marked(harness, tab))
    XCTAssertNotNil(harness.applet.content.dialogView.shown)

    harness.applet.content.dialogView.accept()

    await harness.host.until("the rebuilt tab loads") {
      tab.webView !== view && tab.pageTitle == "A" && !tab.isLoading
    }

    for _ in 0..<200 { await Task.yield() }

    XCTAssertEqual(harness.count("GET", "/after-confirm"), 0, "the page resumed")
    XCTAssertNil(marked(harness, tab))
  }

  /// Catches a dialog that hears its answer while the old view is still attached. The old page would
  /// then resume. A spy dialog stands for the page's own: it records, at the moment WebKit's handler
  /// would run, whether the old view still had its delegate and its place in the window.
  func testTheOldViewIsDetachedBeforeTheDialogHearsItsAnswer() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    try await script(driver, "return 1", on: reference)

    let old = tab.webView
    var attached: [Bool] = []

    harness.applet.tab(
      tab,
      present: PageDialog(kind: .confirm, message: "m", source: "s", tab: tab) { _ in
        attached.append(old.navigationDelegate != nil || old.superview != nil)
      })

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertNotNil(marked(harness, tab))

    harness.applet.content.dialogView.accept()

    XCTAssertEqual(attached, [false], "the dialog was answered with the old view still attached")
  }

  // MARK: Marker action

  /// Catches a "Rebuild Tab" that loses typed text without asking, or that asks and ignores the
  /// answer. A declined question keeps the marker and rebuilds nothing, and the call returns at once.
  func testRebuildTabAsksTheUnsentInputQuestionFirstAndDecliningKeepsTheMarker() async throws {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/input", titled: "Input")

    try await script(driver, "return 1", on: reference)
    await type("typed", into: tab, in: harness)

    harness.applet.grantDidEnd(driver.grant)

    let view = tab.webView

    harness.host.recording.answer = false

    XCTAssertTrue(
      harness.applet.performMarkerAction(.rebuildTab, kind: .runEnded, on: tab.id))
    XCTAssertTrue(harness.host.recording.confirmations.isEmpty, "the call waited for the question")

    await harness.host.until("the question is asked") {
      !harness.host.recording.confirmations.isEmpty
    }

    XCTAssertTrue(harness.host.recording.confirmations[0].detail.contains("not sent"))
    XCTAssertTrue(tab.webView === view)
    XCTAssertNotNil(marked(harness, tab))

    harness.host.recording.answer = true

    XCTAssertTrue(
      harness.applet.performMarkerAction(.rebuildTab, kind: .runEnded, on: tab.id))

    await harness.host.until("the tab is rebuilt") { tab.webView !== view }
    await harness.host.until("the tab loads") { tab.pageTitle == "Input" && !tab.isLoading }

    XCTAssertNil(marked(harness, tab))
  }

  /// Catches a "Rebuild Tab" on a tab with no unsent input that asks. It rebuilds at once. An action
  /// for a tab with no marker is refused.
  func testRebuildTabWithNoUnsentInputRebuildsWithNoQuestion() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/form", titled: "Form")

    try await script(
      driver, "setTimeout(function () { document.forms[0].submit() }, 0); return 1", on: reference)
    await harness.host.until("the post result shows") {
      tab.pageTitle == "Posted" && !tab.isLoading
    }

    XCTAssertFalse(harness.applet.performMarkerAction(.rebuildTab, kind: .runEnded, on: tab.id))

    harness.applet.grantDidEnd(driver.grant)

    let view = tab.webView

    XCTAssertTrue(harness.applet.performMarkerAction(.rebuildTab, kind: .runEnded, on: tab.id))

    await harness.host.until("the tab is rebuilt") { tab.webView !== view }

    XCTAssertTrue(harness.host.recording.confirmations.isEmpty)
    XCTAssertEqual(harness.count("POST", "/result"), 1, "the rebuild resent the form")
  }

  // MARK: Pop-ups and focus

  /// Catches a pop-up a scripted page opened that escapes the cleanup. It is rebuilt at run end like
  /// the tab that opened it.
  func testAPopUpOpenedByAScriptedPageIsRebuiltLikeTheOthers() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/popup-source", titled: "Source")

    let opener = try driver.fields(
      driver.send(
        "run-gesture-script",
        ["source": .string("window.open('/popup'); return 1"), "world": .string("page")],
        on: reference, holding: driver.powers.union([.browserInput])))

    guard case .string(let handle)? = opener["handle"] else { return XCTFail("no handle") }

    _ = try await driver.outcome(of: handle, on: reference)
    await harness.host.until("the pop-up opens and loads") {
      harness.applet.tabCount == 3 && harness.applet.tabs.last?.pageTitle == "Popup"
        && harness.applet.tabs.last?.isLoading == false
    }

    let popup = try XCTUnwrap(harness.applet.tabs.last)

    XCTAssertNotNil(harness.applet.popupOwners[popup.id])

    let view = popup.webView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertFalse(popup.webView === view, "the pop-up kept its page")
    XCTAssertNil(harness.applet.popupOwners[popup.id])
  }

  /// Catches a spared pop-up that shows no run-ended marker until some later refresh. A pop-up the
  /// run's script opened is in no owner table, and a grant end refreshed only the owner table's
  /// tabs. The marker must be on the published entry as soon as the grant ends.
  func testASparedPopUpShowsTheRunEndedMarkerAtOnce() async throws {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/popup-source", titled: "Source")

    let opener = try driver.fields(
      driver.send(
        "run-gesture-script",
        ["source": .string("window.open('/input'); return 1"), "world": .string("page")],
        on: reference, holding: driver.powers.union([.browserInput])))

    guard case .string(let handle)? = opener["handle"] else { return XCTFail("no handle") }

    _ = try await driver.outcome(of: handle, on: reference)
    await harness.host.until("the pop-up opens and loads") {
      harness.applet.tabCount == 3 && harness.applet.tabs.last?.pageTitle == "Input"
        && harness.applet.tabs.last?.isLoading == false
    }

    let popup = try XCTUnwrap(harness.applet.tabs.last)

    harness.applet.selectTab(id: popup.id)
    XCTAssertTrue(harness.tab === popup, "the pop-up is not the selected tab")
    harness.window?.makeFirstResponder(popup.webView)
    await type("typed", into: popup, in: harness)

    XCTAssertNotNil(harness.applet.popupOwners[popup.id])
    XCTAssertNil(harness.applet.tabOwner(of: popup.id))

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(harness.applet.showsRunEnded(popup), "the pop-up was not spared")
    XCTAssertNotNil(marked(harness, popup), "the spared pop-up's entry shows no marker")
  }

  /// Catches a rebuilt view that takes the keyboard away, or one that keeps the old settings. The
  /// fresh view holds focus when the old one did, and carries the default zoom and user agent.
  func testTheFreshViewTakesKeyFocusBackAndHasDefaultPageSettings() async throws {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    harness.window?.makeFirstResponder(tab.webView)
    try await script(driver, "return 1", on: reference)

    let old = tab.webView

    old.customUserAgent = "controller-agent"
    old.pageZoom = 2

    harness.applet.grantDidEnd(driver.grant)

    await harness.host.until("the rebuilt tab loads") {
      tab.webView !== old && tab.pageTitle == "A" && !tab.isLoading
    }

    XCTAssertTrue((tab.webView.customUserAgent ?? "").isEmpty)
    XCTAssertEqual(tab.webView.pageZoom, 1)

    let responder = harness.window?.firstResponder as? NSView

    XCTAssertTrue(responder?.isDescendant(of: tab.webView) == true)
  }

  /// Records whether session storage survives a rebuild, since the proposal asks that it be
  /// recorded. The new view restores WebKit's history record for the tab, and the test pins what
  /// that does with a page's session storage.
  func testSessionStorageAcrossARunEndRebuildIsRecorded() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    try await script(driver, "sessionStorage.setItem('k', 'v'); return 1", on: reference)

    let old = tab.webView

    harness.applet.grantDidEnd(driver.grant)

    await harness.host.until("the rebuilt tab loads") {
      tab.webView !== old && tab.pageTitle == "A" && !tab.isLoading
    }

    let kept = await harness.run("sessionStorage.getItem('k')")

    XCTAssertTrue(
      kept is NSNull || kept == nil, "session storage survives: \(String(describing: kept))")
  }

  // MARK: Service workers

  /// Catches a worker a run registered that outlives it. The registration made during the run is
  /// gone after run end. The test uses a persistent store under a throwaway identifier, since an
  /// in-memory store reports no registration records.
  func testWorkerRegistrationsNewSinceRunStartAreRemoved() async throws {
    let identifier = UUID()
    let harness = try await make(dataStore: WKWebsiteDataStore(forIdentifier: identifier))

    defer {
      harness.stop()

      Task { try? await WKWebsiteDataStore.remove(forIdentifier: identifier) }
    }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    try await script(
      driver,
      "await navigator.serviceWorker.register('/sw.js'); await navigator.serviceWorker.ready; return 1",
      on: reference)

    let during = await harness.applet.serviceWorkerData.sites()

    XCTAssertFalse(during.isEmpty, "no worker registered, so the test proves nothing")

    harness.applet.grantDidEnd(driver.grant)

    await harness.eventuallyAsync("the registration is removed") {
      await harness.applet.serviceWorkerData.sites().isEmpty
    }

  }

  /// Catches a worker a site already had that a run's end removes. The user's own tab registered
  /// one before the run, so the site's record holds a registration at run start, and a worker the
  /// run adds on the same site is kept with it, since a record covers a whole site.
  func testARegistrationASiteAlreadyHadRemainsAfterRunEnd() async throws {
    let identifier = UUID()
    let harness = try await make(dataStore: WKWebsiteDataStore(forIdentifier: identifier))

    defer {
      harness.stop()

      Task { try? await WKWebsiteDataStore.remove(forIdentifier: identifier) }
    }

    await harness.load("/a", expecting: "A")
    _ = await harness.tab.webView.callAsyncJavaScriptOrNil(
      "var r = await navigator.serviceWorker.register('/sw.js'); await navigator.serviceWorker.ready; return 1"
    )

    let before = await harness.applet.serviceWorkerData.sites()

    XCTAssertFalse(before.isEmpty, "no worker registered, so the test proves nothing")

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/b", titled: "B")

    try await script(
      driver, "await navigator.serviceWorker.register('/sw2.js'); return 1", on: reference)

    harness.applet.grantDidEnd(driver.grant)

    for _ in 0..<100 { await Task.yield() }

    let after = await harness.applet.serviceWorkerData.sites()

    XCTAssertEqual(after, before)
  }

  /// Catches a script that runs before the run-start record is done, which would let it register a
  /// worker the record cannot tell from an old one. The first script waits for the record, and runs
  /// when it finishes.
  func testTheRunStartRecordFinishesBeforeTheRunsFirstScriptRuns() async throws {
    let harness = try await make()
    defer { harness.stop() }

    var release: CheckedContinuation<Void, Never>?

    harness.applet.serviceWorkerData = ServiceWorkerData(
      fetch: {
        await withCheckedContinuation { release = $0 }

        return []
      },
      remove: { _ in })

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    let handle = try driver.run("window.ran = 1; return 1", on: reference, world: "page")

    await harness.eventually("the record starts") { release != nil }

    let ran = await harness.run("typeof window.ran")

    XCTAssertEqual(ran as? String, "undefined", "the script ran before the record finished")
    XCTAssertEqual(try driver.read(handle, offset: 0, on: reference).fields["pending"], .bool(true))

    release?.resume()

    let outcome = try await driver.outcome(of: handle, on: reference)

    XCTAssertEqual(outcome, .text("1"))
  }

  /// Catches app quit that leaves a run's workers with no trace. Closing the applet, as quit does,
  /// ends every live run's record, so the removal starts for exactly the records the run added.
  func testClosingThePaneStartsTheWorkerRemovalOfALiveRun() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let removal = RemovalLog()
    var calls = 0

    harness.applet.serviceWorkerData = ServiceWorkerData(
      fetch: {
        calls += 1

        return calls == 1 ? [] : [ServiceWorkerRecord(site: "127.0.0.1", native: nil)]
      },
      remove: { records in removal.record(records.map(\.site)) })

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    try await script(driver, "return 1", on: reference)

    harness.applet.close()

    await harness.eventually("the removal starts") { !removal.calls.isEmpty }

    XCTAssertEqual(removal.calls, [["127.0.0.1"]])
  }

  /// Catches a removal that reads the store twice and removes every site outside a keep set. A site
  /// that registers a worker between the two reads would go with it. The end reads the store once
  /// and removes exactly the records of that read, so the late site is left alone.
  func testTheRemovalReadsTheStoreOnceAndRemovesOnlyTheRecordsItRead() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let removal = RemovalLog()
    var fetches = 0

    harness.applet.serviceWorkerData = ServiceWorkerData(
      fetch: {
        fetches += 1

        switch fetches {
        case 1: return []
        case 2: return [ServiceWorkerRecord(site: "127.0.0.1", native: nil)]
        default:
          return [
            ServiceWorkerRecord(site: "127.0.0.1", native: nil),
            ServiceWorkerRecord(site: "localhost", native: nil),
          ]
        }
      },
      remove: { records in removal.record(records.map(\.site)) })

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    try await script(driver, "return 1", on: reference)

    harness.applet.grantDidEnd(driver.grant)

    await harness.eventually("the removal runs") { !removal.calls.isEmpty }

    XCTAssertEqual(removal.calls, [["127.0.0.1"]])
    XCTAssertEqual(fetches, 2, "the end read the store more than once")
  }

  /// Catches a script that sends the tab to another site and registers a worker there, which the
  /// tab's host at script start would miss. An injection registers a worker on every document it
  /// runs in, the controller sends the tab to another site, and run end removes the registration
  /// made there. The test uses a persistent store, since an in-memory one reports no records.
  func testAWorkerRegisteredOnASiteTheScriptSentTheTabToIsRemoved() async throws {
    let identifier = UUID()
    let harness = try await make(dataStore: WKWebsiteDataStore(forIdentifier: identifier))

    defer {
      harness.stop()

      Task { try? await WKWebsiteDataStore.remove(forIdentifier: identifier) }
    }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    _ = try driver.fields(
      driver.send(
        "inject-script",
        [
          "source": .string("navigator.serviceWorker.register('/sw.js')"), "at": .string("start"),
          "frames": .string("main"), "world": .string("page"),
        ], on: reference))

    let port = harness.server.url("/b").port ?? 0

    _ = driver.send(
      "navigate", ["url": .string("http://localhost:\(port)/b")], on: reference)
    await harness.host.until("the other site loads") { tab.pageTitle == "B" && !tab.isLoading }
    await harness.eventuallyAsync("a worker registers on the other site") {
      await harness.applet.serviceWorkerData.sites().contains("localhost")
    }

    harness.applet.grantDidEnd(driver.grant)

    await harness.eventuallyAsync("the registration is removed") {
      await harness.applet.serviceWorkerData.sites().isEmpty
    }
  }

  /// Catches a removal with no bound. A store that never answers is given up on after the stated
  /// bound, and the outcome is recorded as not done. The bound is a scheduled timer, so the test
  /// fires it by hand, and a removal that finishes first cancels it.
  func testARemovalThatCannotFinishInItsBoundIsRecordedAsNotDone() async throws {
    let timers = TimerLog()
    var services = BrowserServices.testing(waitScheduler: { seconds, action in
      timers.add(seconds, action)

      return { timers.cancelled += 1 }
    })

    services.resultLimits = ResultLimits.live

    let harness = try await make(services: services)
    defer { harness.stop() }

    var fetches = 0

    harness.applet.serviceWorkerData = ServiceWorkerData(
      fetch: {
        fetches += 1

        if fetches == 1 { return [] }

        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }

        return []
      },
      remove: { _ in })

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    try await script(driver, "return 1", on: reference)

    harness.applet.grantDidEnd(driver.grant)

    await harness.eventually("the bound is scheduled") { !timers.actions.isEmpty }

    XCTAssertEqual(timers.seconds.last, ServiceWorkerLedger.removalBound)
    XCTAssertTrue(harness.applet.workerRemovals.isEmpty, "the removal had no outcome yet")

    timers.actions.last?()

    XCTAssertEqual(harness.applet.workerRemovals, [.timedOut])
  }

  /// Catches a removal that finishes and leaves its timer to fire later. The timer is cancelled and
  /// the outcome is the removal's own.
  func testARemovalThatFinishesCancelsItsBound() async throws {
    let timers = TimerLog()
    let services = BrowserServices.testing(waitScheduler: { seconds, action in
      timers.add(seconds, action)

      return { timers.cancelled += 1 }
    })

    let harness = try await make(services: services)
    defer { harness.stop() }

    var fetches = 0

    harness.applet.serviceWorkerData = ServiceWorkerData(
      fetch: {
        fetches += 1

        return fetches == 1 ? [] : [ServiceWorkerRecord(site: "127.0.0.1", native: nil)]
      },
      remove: { _ in })

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    try await script(driver, "return 1", on: reference)

    harness.applet.grantDidEnd(driver.grant)

    await harness.eventually("the removal ends") { !harness.applet.workerRemovals.isEmpty }

    XCTAssertEqual(harness.applet.workerRemovals, [.removed(1)])
    XCTAssertEqual(timers.cancelled, 1)
  }

  // MARK: Handles a change of control ended

  /// Catches a command that names a handle a change of control ended and is told only that none is
  /// held. The refusal keeps its kind and names the change and its number, for an injection and for
  /// a result. A handle that never existed gets the plain refusal, with no change named.
  func testACommandNamingAHandleTheChangeEndedIsToldWhichChange() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let injection = try driver.fields(
      driver.send(
        "inject-script",
        ["source": .string("window.inj = 1"), "at": .string("start"), "frames": .string("main")],
        on: reference))
    let result = try driver.run("return 1", on: reference, world: "page")

    _ = try await driver.outcome(of: result, on: reference)

    guard case .string(let injectionID)? = injection["injection"] else {
      return XCTFail("no injection ID in \(injection)")
    }

    harness.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 99))
    harness.applet.setOwner(driver.grant, for: tab.id)

    let change = try XCTUnwrap(harness.applet.eventHub.change(of: tab.id))

    let removed = try XCTUnwrap(
      driver.error(
        driver.send("remove-injection", ["injection": .string(injectionID)], on: reference)))
    let read = try XCTUnwrap(
      driver.error(
        driver.send(
          "read-result", ["handle": .string(result), "offset": .number(0)], on: reference)))
    let unknown = try XCTUnwrap(
      driver.error(driver.send("remove-injection", ["injection": .string("i999")], on: reference)))

    for error in [removed, read] {
      XCTAssertEqual(error.code, .notFound)
      XCTAssertTrue(error.message.contains("change of control \(change)"), error.message)
    }

    XCTAssertEqual(unknown.code, .notFound)
    XCTAssertFalse(unknown.message.contains("change of control"), unknown.message)
  }

  /// Catches a record of ended handles that grows without bound, or keeps the oldest. It holds its
  /// most recent entries, a handle recorded again counts as recent, and a closed tab's go.
  func testTheRecordOfEndedHandlesIsBounded() {
    let record = EndedHandles()
    let tab = AppletTabID(epoch: 1, serial: 1)
    let other = AppletTabID(epoch: 1, serial: 2)

    func key(_ id: Int, _ on: AppletTabID? = nil) -> EndedHandles.Key {
      EndedHandles.Key(kind: .result, tab: on ?? tab, id: "h\(id)")
    }

    for id in 0..<(EndedHandles.limit + 40) { record.record(key(id), change: UInt64(id)) }

    XCTAssertEqual(record.count, EndedHandles.limit)
    XCTAssertNil(record.change(of: key(0)), "the oldest entry was kept")
    XCTAssertNil(record.change(of: key(39)))
    XCTAssertEqual(record.change(of: key(40)), 40)
    XCTAssertEqual(record.change(of: key(EndedHandles.limit + 39)), UInt64(EndedHandles.limit + 39))

    record.record(key(40), change: 900)

    for id in 0..<39 { record.record(key(1000 + id), change: 1) }

    XCTAssertEqual(record.change(of: key(40)), 900, "a handle recorded again left first")
    XCTAssertEqual(record.count, EndedHandles.limit)

    record.record(key(5, other), change: 2)
    record.forget(tabs: [other])

    XCTAssertNil(record.change(of: key(5, other)))
  }

  /// Catches a spared tab that keeps the run-ended marker after the host gives it back to a live
  /// owner. Its run is the same controller's again, so the marker no longer says the run ended.
  func testASparedTabThatGoesBackToALiveOwnerLosesTheMarker() async throws {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/input", titled: "Input")

    try await script(driver, "window.alive = 1; return 1", on: reference)
    await type("typed", into: tab, in: harness)

    harness.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 99))

    XCTAssertNotNil(marked(harness, tab), "the change did not spare the tab")

    harness.applet.setOwner(driver.grant, for: tab.id)
    harness.applet.refresh(.changed(tab.id))

    XCTAssertNil(marked(harness, tab))
  }
}

extension WKWebView {
  /// Runs a page-world async function body and returns its value, or nil when it threw.
  @MainActor
  func callAsyncJavaScriptOrNil(_ body: String) async -> Any? {
    try? await callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
  }
}

@MainActor
final class RemovalLog {
  private(set) var calls: [[String]] = []

  func record(_ sites: [String]) {
    calls.append(sites)
  }
}

/// A scheduler a test fires by hand. It records each bound it was asked for.
@MainActor
final class TimerLog {
  private(set) var seconds: [Double] = []
  private(set) var actions: [@MainActor () -> Void] = []
  var cancelled = 0

  func add(_ time: Double, _ action: @escaping @MainActor () -> Void) {
    seconds.append(time)
    actions.append(action)
  }
}
