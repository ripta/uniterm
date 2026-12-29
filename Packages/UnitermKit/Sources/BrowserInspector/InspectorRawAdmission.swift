import Foundation

/// Why a raw command is refused. The name is what a script sees.
public enum RawRefusal: String, Sendable, CaseIterable {
  /// The frontend turns domains on and off, and the bridge routes targets and workers.
  case frontendOwned = "frontend-owned"

  /// A typed command already owns the effect, with its own limits and its own reset.
  case typedRoute = "typed-route"

  /// The result has no size bound before WebKit sends it.
  case unboundedBulk = "unbounded-bulk"

  /// The effect reaches state that other tabs or the user's browser share.
  case sharedScope = "shared-scope"

  /// The command installs state in the inspector that this build cannot take back.
  case noReset = "no-reset"

  /// The effect shows on the user's screen.
  case userVisible = "user-visible"

  /// The command navigates the page or captures what it shows.
  case navigationOrCapture = "navigation-or-capture"

  /// The scope of the effect was not measured, so the command fails closed.
  case unmeasured

  /// The command is not in the table, or the target type is not served.
  case unknown
}

/// One protocol command, as the table classifies it.
enum RawCommand: Equatable, Sendable {
  /// What an admitted command does to the page.
  enum Effect: String, Sendable {
    /// It reads, or releases objects the controller's own group holds.
    case read

    /// It edits the tab's document or style sheets, which end with the document.
    case pageState

    /// It runs the page's code or creates objects in the controller's group, which a reset
    /// releases.
    case pageCode
  }

  case admitted(Effect, signature: String)
  case refused(RawRefusal)

  var isAdmitted: Bool {
    if case .admitted = self { return true }

    return false
  }
}

/// What a raw call needs checked beyond the table.
public enum RawFailure: Error, Equatable, Sendable, CustomStringConvertible {
  case refused(RawRefusal)
  case badParameters(String)
  case needsBrowserInput
  case needsBrowserScript
  case objectRefused
  case workerRefused(String)

  /// The running WebKit no longer registers the command, or registers it with other parameters.
  case drifted(String)

  public var name: String {
    switch self {
    case .refused(let reason): return "method-refused:\(reason.rawValue)"
    case .badParameters: return "bad-parameters"
    case .needsBrowserInput: return "needs-browser-input"
    case .needsBrowserScript: return "needs-browser-script"
    case .objectRefused: return "object-refused"
    case .workerRefused: return "worker-refused"
    case .drifted: return "method-refused:webkit-changed"
    }
  }

  public var description: String {
    switch self {
    case .refused(let reason): return "the command is refused: \(reason.rawValue)"
    case .badParameters(let why): return "bad parameters: \(why)"
    case .needsBrowserInput:
      return "running code with a user gesture needs browser input as well as browser inspector raw"
    case .needsBrowserScript:
      return
        "running page code, or changing the page, needs browser script as well as browser inspector "
        + "raw, since page code can write the origin's storage and cookies, send requests, and "
        + "navigate"
    case .objectRefused: return "an object id has a format the frontend does not know"
    case .workerRefused(let why): return "the worker is refused: \(why)"
    case .drifted(let why):
      return "the command is refused, since WebKit changed on this version of macOS: \(why)"
    }
  }
}

/// The raw protocol surface. A raw command is admitted only when the tested adapter has an effect
/// scope and a reset for it. The table names every command the shipped frontend registers for the
/// page target, and a command it does not name is refused.
///
/// The table, the event rules, and the limits are hashed into the adapter revision, so a change
/// to any of them needs a new smoke run. The bridge checks the same table again before it sends.
public enum InspectorRawAdmission {
  /// The one object group every raw call that creates objects uses. A reset releases it.
  public static let group = "uniterm-raw"

  /// The most a raw command's parameters take, in bytes. It leaves room for the framing inside the
  /// frontend's command limit.
  public static let maxParameterBytes = 24 * 1024

  /// What one tab holds in flight, and in subscriptions.
  public static let maxInFlight = 4
  public static let maxSubscriptions = 32

  /// The most a raw result keeps and forwards. WebKit relays the whole result through the app
  /// before the frontend can measure it, so this bounds what is kept and not the relay.
  public static let maxResultBytes = NetworkLimits.bodyBytes

  /// The largest reply the frontend parses, in characters. A longer one is refused with its size.
  nonisolated(unsafe) static var parseChars = 32 * 1024 * 1024

  /// A reply up to this size is answered inline. A larger one goes through the body transfer.
  public static let inlineBytes = InspectorLimits.maxForwardedMessageBytes

  /// The most results one pending-index page of `IndexedDB.requestData` may ask for.
  static let maxPageSize = 100

  static let workerMethods: Set<String> = [
    "Runtime.parse", "Runtime.evaluate", "Runtime.awaitPromise", "Runtime.callFunctionOn",
    "Runtime.getPreview", "Runtime.getProperties", "Runtime.getDisplayableProperties",
    "Runtime.getCollectionEntries", "Runtime.releaseObject", "Runtime.releaseObjectGroup",
  ]

  /// Commands whose `objectGroup` the bridge sets to `group`, whatever the caller sent.
  static let groupMethods: Set<String> = [
    "Runtime.evaluate", "Runtime.getCollectionEntries", "Runtime.releaseObjectGroup",
    "DOM.resolveNode", "Network.resolveWebSocket", "Canvas.resolveContext",
    "Animation.resolveAnimation",
  ]

  // MARK: The table

  static func classify(_ method: String) -> RawCommand {
    table[method] ?? .refused(.unknown)
  }

  static func isAdmitted(_ method: String) -> Bool { classify(method).isAdmitted }

  /// Whether an admitted command runs the page's code or changes its document or style sheets, so
  /// the tab counts as scripted and is rebuilt when the run ends.
  public static func changesPage(_ method: String) -> Bool {
    guard case .admitted(let effect, _) = classify(method) else { return false }

    return effect != .read
  }

  static var admittedMethods: [String] {
    table.filter { $0.value.isAdmitted }.keys.sorted()
  }

  static let table: [String: RawCommand] = {
    var table: [String: RawCommand] = [:]

    func admit(_ effect: RawCommand.Effect, _ entries: [(String, String)]) {
      for (name, signature) in entries { table[name] = .admitted(effect, signature: signature) }
    }

    func refuse(_ reason: RawRefusal, _ names: [String]) {
      for name in names { table[name] = .refused(reason) }
    }

    admit(
      .read,
      [
        ("Animation.requestEffect", "animationId:string"),
        ("Animation.requestEffectTarget", "animationId:string"),
        (
          "CSS.getMatchedStylesForNode",
          "nodeId:number,includePseudo:boolean?,includeInherited:boolean?"
        ),
        ("CSS.getInlineStylesForNode", "nodeId:number"),
        ("CSS.getComputedStyleForNode", "nodeId:number"),
        ("CSS.getAllStyleSheets", ""),
        ("CSS.getStyleSheet", "styleSheetId:string"),
        ("CSS.getStyleSheetText", "styleSheetId:string"),
        ("CSS.getSupportedCSSProperties", ""),
        ("CSS.getFontDataForNode", "nodeId:number"),
        ("CSS.getSupportedSystemFontFamilyNames", ""),
        ("Canvas.requestNode", "canvasId:string"),
        ("Canvas.requestClientNodes", "canvasId:string"),
        ("Canvas.requestShaderSource", "programId:string,shaderType:string"),
        ("Console.getLoggingChannels", ""),
        ("DOM.getDocument", ""),
        ("DOM.requestChildNodes", "nodeId:number,depth:number?"),
        ("DOM.requestAssignedSlot", "nodeId:number"),
        ("DOM.requestAssignedNodes", "slotElementId:number"),
        ("DOM.getSupportedEventNames", ""),
        ("DOM.getEventListenersForNode", "nodeId:number,includeAncestors:boolean?"),
        ("DOM.getAccessibilityPropertiesForNode", "nodeId:number"),
        ("DOM.getOuterHTML", "nodeId:number"),
        ("DOM.getAttributes", "nodeId:number"),
        ("DOM.getMediaStats", "nodeId:number"),
        ("DOM.querySelector", "nodeId:number,selector:string"),
        ("DOM.querySelectorAll", "nodeId:number,selector:string"),
        ("DOM.pushNodeByPathToFrontend", "path:string"),
        ("DOM.requestNode", "objectId:string"),
        ("DOMStorage.getDOMStorageItems", "storageId:object"),
        ("Debugger.getFunctionDetails", "functionId:string"),
        ("IndexedDB.requestDatabaseNames", "securityOrigin:string"),
        ("IndexedDB.requestDatabase", "securityOrigin:string,databaseName:string"),
        (
          "IndexedDB.requestData",
          "securityOrigin:string,databaseName:string,objectStoreName:string,indexName:string,"
            + "skipCount:number,pageSize:number,keyRange:object?"
        ),
        ("LayerTree.layersForNode", "nodeId:number"),
        ("LayerTree.reasonsForCompositingLayer", "layerId:string"),
        ("Network.getSerializedCertificate", "requestId:string"),
        ("Page.getResourceTree", ""),
        (
          "Page.searchInResource",
          "frameId:string,url:string,query:string,caseSensitive:boolean?,isRegex:boolean?,"
            + "requestId:string?"
        ),
        ("Page.searchInResources", "text:string,caseSensitive:boolean?,isRegex:boolean?"),
        ("Runtime.parse", "source:string"),
        ("Runtime.getPreview", "objectId:string"),
        (
          "Runtime.getProperties",
          "objectId:string,ownProperties:boolean?,fetchStart:number?,fetchCount:number?,"
            + "generatePreview:boolean?"
        ),
        (
          "Runtime.getDisplayableProperties",
          "objectId:string,fetchStart:number?,fetchCount:number?,generatePreview:boolean?"
        ),
        ("Runtime.releaseObject", "objectId:string"),
        ("Runtime.releaseObjectGroup", "objectGroup:string"),
      ])

    admit(
      .pageState,
      [
        ("CSS.setStyleSheetText", "styleSheetId:string,text:string"),
        ("CSS.setStyleText", "styleId:object,text:string"),
        ("CSS.setRuleSelector", "ruleId:object,selector:string"),
        ("CSS.setGroupingHeaderText", "ruleId:object,headerText:string"),
        ("DOM.setNodeName", "nodeId:number,name:string"),
        ("DOM.setNodeValue", "nodeId:number,value:string"),
        ("DOM.removeNode", "nodeId:number"),
        ("DOM.setAttributeValue", "nodeId:number,name:string,value:string"),
        ("DOM.setAttributesAsText", "nodeId:number,text:string,name:string?"),
        ("DOM.removeAttribute", "nodeId:number,name:string"),
        ("DOM.setOuterHTML", "nodeId:number,outerHTML:string"),
        ("DOM.insertAdjacentHTML", "nodeId:number,position:string,html:string"),
        ("DOM.moveTo", "nodeId:number,targetNodeId:number,insertBeforeNodeId:number?"),
      ])

    admit(
      .pageCode,
      [
        ("Animation.resolveAnimation", "animationId:string,objectGroup:string?"),
        ("Canvas.resolveContext", "canvasId:string,objectGroup:string?"),
        ("DOM.resolveNode", "nodeId:number,objectGroup:string?"),
        ("Network.resolveWebSocket", "requestId:string,objectGroup:string?"),
        (
          "Runtime.evaluate",
          "expression:string,objectGroup:string?,includeCommandLineAPI:boolean?,"
            + "doNotPauseOnExceptionsAndMuteConsole:boolean?,contextId:number?,"
            + "returnByValue:boolean?,generatePreview:boolean?,saveResult:boolean?,"
            + "emulateUserGesture:boolean?"
        ),
        (
          "Runtime.awaitPromise",
          "promiseObjectId:string,returnByValue:boolean?,generatePreview:boolean?,"
            + "saveResult:boolean?"
        ),
        (
          "Runtime.callFunctionOn",
          "objectId:string,functionDeclaration:string,arguments:object?,"
            + "doNotPauseOnExceptionsAndMuteConsole:boolean?,returnByValue:boolean?,"
            + "generatePreview:boolean?,emulateUserGesture:boolean?,awaitPromise:boolean?"
        ),
        (
          "Runtime.getCollectionEntries",
          "objectId:string,objectGroup:string?,fetchStart:number?,fetchCount:number?"
        ),
      ])

    let toggles = [
      "Animation", "Browser", "CSS", "Canvas", "Console", "DOMStorage", "Debugger", "Heap",
      "IndexedDB", "Inspector", "LayerTree", "Memory", "Network", "Page", "Runtime", "Timeline",
      "Worker",
    ]

    refuse(.frontendOwned, toggles.flatMap { ["\($0).enable", "\($0).disable"] })
    refuse(
      .frontendOwned,
      [
        "Inspector.initialized", "Worker.initialized", "Worker.sendMessageToWorker",
        "Target.setPauseOnStart", "Target.resume", "Target.sendMessageToTarget",
      ])

    refuse(
      .typedRoute,
      [
        "Debugger.pause", "Debugger.resume", "Debugger.stepOver", "Debugger.stepInto",
        "Debugger.stepOut", "Debugger.stepNext", "Debugger.continueUntilNextRunLoop",
        "Debugger.continueToLocation", "Debugger.setPauseOnExceptions",
        "Debugger.setBreakpointsActive", "Debugger.setBreakpointByUrl", "Debugger.setBreakpoint",
        "Debugger.removeBreakpoint", "Debugger.evaluateOnCallFrame",
        "ScriptProfiler.startTracking", "ScriptProfiler.stopTracking", "Network.getResponseBody",
        "Network.setResourceCachingDisabled", "Network.setInterceptionEnabled",
        "Network.addInterception", "Network.removeInterception", "Network.interceptContinue",
        "Network.interceptWithRequest", "Network.interceptWithResponse",
        "Network.interceptRequestWithResponse", "Network.interceptRequestWithError",
      ])

    refuse(
      .unboundedBulk,
      [
        "CPUProfiler.startTracking", "CPUProfiler.stopTracking", "Heap.gc", "Heap.snapshot",
        "Heap.startTracking", "Heap.stopTracking", "Heap.getPreview", "Heap.getRemoteObject",
        "Memory.startTracking", "Memory.stopTracking", "Page.getResourceContent",
      ])

    refuse(
      .sharedScope,
      [
        "Console.setLoggingChannelLevel", "DOMStorage.setDOMStorageItem",
        "DOMStorage.removeDOMStorageItem", "DOMStorage.clearDOMStorageItems",
        "IndexedDB.clearObjectStore", "Page.getCookies", "Page.setCookie", "Page.deleteCookie",
        "ServiceWorker.getInitializationInfo",
      ])

    refuse(
      .noReset,
      [
        "Animation.startTracking", "Animation.stopTracking", "Audit.setup", "Audit.run",
        "Audit.teardown", "Canvas.setRecordingAutoCaptureFrameCount", "Canvas.startRecording",
        "Canvas.stopRecording", "Canvas.updateShader", "Canvas.setShaderProgramDisabled",
        "Canvas.setShaderProgramHighlighted", "CSS.createStyleSheet", "CSS.addRule",
        "CSS.forcePseudoState", "CSS.setLayoutContextTypeChangedMode", "Console.clearMessages",
        "Console.setConsoleClearAPIEnabled", "DOM.setEventListenerDisabled", "DOM.performSearch",
        "DOM.getSearchResults", "DOM.discardSearchResults", "DOM.setBreakpointForEventListener",
        "DOM.removeBreakpointForEventListener", "DOM.undo", "DOM.redo", "DOM.markUndoableState",
        "DOM.setInspectedNode", "DOM.setAllowEditingUserAgentShadowTrees",
        "DOM.getDataBindingsForNode", "DOM.getAssociatedDataForNode",
        "DOMDebugger.setDOMBreakpoint", "DOMDebugger.removeDOMBreakpoint",
        "DOMDebugger.setEventBreakpoint", "DOMDebugger.removeEventBreakpoint",
        "DOMDebugger.setURLBreakpoint", "DOMDebugger.removeURLBreakpoint",
        "Debugger.setAsyncStackTraceDepth", "Debugger.addSymbolicBreakpoint",
        "Debugger.removeSymbolicBreakpoint", "Debugger.setPauseOnDebuggerStatements",
        "Debugger.setPauseOnAssertions", "Debugger.setPauseOnMicrotasks",
        "Debugger.setPauseForInternalScripts", "Debugger.setShouldBlackboxURL",
        "Debugger.setBlackboxBreakpointEvaluations", "Network.setExtraHTTPHeaders",
        "Page.overrideUserAgent", "Page.overrideSetting", "Page.overrideUserPreference",
        "Page.setBootstrapScript", "Page.setShowRulers", "Page.setShowPaintRects",
        "Page.setEmulatedMedia", "Runtime.saveResult", "Runtime.setSavedResultAlias",
        "Runtime.enableTypeProfiler", "Runtime.disableTypeProfiler",
        "Runtime.enableControlFlowProfiler", "Runtime.disableControlFlowProfiler",
        "Runtime.getRuntimeTypesForVariablesAtOffsets", "Runtime.getBasicBlocks",
        "Timeline.start", "Timeline.stop", "Timeline.setInstruments",
        "Timeline.setAutoCaptureEnabled",
      ])

    refuse(
      .userVisible,
      [
        "DOM.setInspectModeEnabled", "DOM.highlightNode", "DOM.highlightNodeList",
        "DOM.hideHighlight", "DOM.highlightRect", "DOM.highlightQuad", "DOM.highlightSelector",
        "DOM.highlightFrame", "DOM.showGridOverlay", "DOM.hideGridOverlay",
        "DOM.showFlexOverlay", "DOM.hideFlexOverlay", "DOM.focus",
      ])

    refuse(
      .navigationOrCapture,
      [
        "Network.loadResource", "Page.reload", "Page.snapshotNode", "Page.snapshotRect",
        "Page.archive", "Canvas.requestContent", "LayerTree.requestContent",
      ]
    )

    refuse(
      .unmeasured,
      ["Debugger.getScriptSource", "Debugger.searchInContent", "Debugger.getBreakpointLocations"])

    return table
  }()

  // MARK: Events

  /// Events no raw subscription may name. A target wrapper would let a script address a target
  /// the router has not validated. A tracking event belongs to a refused bulk command, and an
  /// interception event belongs to the typed network control.
  static let excludedEvents: Set<String> = [
    "Console.heapSnapshot", "Network.requestIntercepted", "Network.responseIntercepted",
  ]

  static let excludedEventDomains: Set<String> = [
    "Target", "Worker", "Inspector", "Heap", "ScriptProfiler", "CPUProfiler", "Memory", "Timeline",
  ]

  public static func admits(event name: String) -> Bool {
    guard InspectorAdmission.isWellFormed(name), !excludedEvents.contains(name),
      let domain = name.split(separator: ".").first,
      !excludedEventDomains.contains(String(domain))
    else { return false }

    return true
  }

  // MARK: Parameters

  /// Checks one call against the table and the parameter rules that need no frontend state. The
  /// bridge checks the same rules again, and adds the ones that read the frontend's contexts and
  /// frames. `gesture` says whether the call may give the page activation, which needs a caller
  /// that holds browser input and a program to charge it to, and `script` whether it holds browser
  /// script, which a command that runs page code or changes the page needs.
  public static func check(
    method: String, params: [String: Any], worker: Bool, gesture: Bool, script: Bool
  ) throws(RawFailure) {
    switch classify(method) {
    case .refused(let reason): throw .refused(reason)
    case .admitted: break
    }

    if changesPage(method), !script { throw .needsBrowserScript }

    if worker {
      guard workerMethods.contains(method) else {
        throw .workerRefused("\(method) is not served for a worker")
      }

      if params["contextId"] != nil { throw .workerRefused("a worker has no context to name") }
    }

    guard JSONSerialization.isValidJSONObject(params),
      let data = try? JSONSerialization.data(withJSONObject: params),
      data.count <= maxParameterBytes
    else { throw .badParameters("the parameters are at most \(maxParameterBytes) bytes of JSON") }

    if (params["includeCommandLineAPI"] as? Bool) == true {
      throw .badParameters("includeCommandLineAPI would reach the clipboard and the inspector")
    }

    if (params["saveResult"] as? Bool) == true {
      throw .badParameters("saveResult would keep a value in the frontend's own history")
    }

    if (params["emulateUserGesture"] as? Bool) == true, !gesture { throw .needsBrowserInput }

    var named: [String] = []

    for key in ["objectId", "promiseObjectId", "functionId"] {
      if let value = params[key] {
        guard let text = value as? String else { throw .objectRefused }

        named.append(text)
      }
    }

    if let arguments = params["arguments"] {
      guard let list = arguments as? [Any] else { throw .badParameters("arguments is a list") }

      for case let argument as [String: Any] in list {
        if let value = argument["objectId"] {
          guard let text = value as? String else { throw .objectRefused }

          named.append(text)
        }
      }
    }

    for text in named where !isObjectID(text) { throw .objectRefused }

    if method == "IndexedDB.requestData" {
      guard let size = (params["pageSize"] as? NSNumber)?.intValue, (1...maxPageSize).contains(size)
      else { throw .badParameters("pageSize is 1 to \(maxPageSize)") }
    }
  }

  /// Whether `text` reads exactly `{"injectedScriptId":N,"id":M}`, the format measured on this
  /// build. Any other format fails closed.
  static func isObjectID(_ text: String) -> Bool {
    guard text.utf8.count <= 256,
      let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      Set(object.keys) == ["id", "injectedScriptId"],
      object["id"] is NSNumber, object["injectedScriptId"] is NSNumber
    else { return false }

    return true
  }

  /// The commands that run page code or change the page, which need browser script.
  static var changingMethods: [String] {
    admittedMethods.filter { changesPage($0) }
  }

  // MARK: Revision

  /// The text the adapter revision hashes.
  static var canonical: String {
    var lines: [String] = [
      "raw group \(group) params \(maxParameterBytes) flight \(maxInFlight) "
        + "subscriptions \(maxSubscriptions) result \(maxResultBytes) inline \(inlineBytes) "
        + "page \(maxPageSize)",
      "raw excluded events \(excludedEvents.sorted().joined(separator: ","))",
      "raw excluded domains \(excludedEventDomains.sorted().joined(separator: ","))",
      "raw worker methods \(workerMethods.sorted().joined(separator: ","))",
      "raw group methods \(groupMethods.sorted().joined(separator: ","))",
    ]

    for name in table.keys.sorted() {
      switch table[name]! {
      case .admitted(let effect, let signature):
        lines.append("raw command \(name) \(effect.rawValue) (\(signature))")
      case .refused(let reason):
        lines.append("raw command \(name) refused \(reason.rawValue)")
      }
    }

    return lines.joined(separator: "\n")
  }

  /// The command that ends what raw calls made. Raw does not start without it, since nothing else
  /// releases their objects.
  static let resetMethod = "Runtime.releaseObjectGroup"

  /// Each admitted command whose live registration differs from the table, with what differs. A
  /// drifted command is refused alone, since the table's reading of it no longer holds.
  static func drift(live: [String: String?], expected: [String: String] = signatures)
    -> [String: String]
  {
    var found: [String: String] = [:]

    for (name, signature) in expected {
      guard let entry = live[name], let registered = entry else {
        found[name] = "raw command \(name) is not registered for the page target"
        continue
      }

      if registered != signature {
        found[name] = "raw command \(name) is (\(registered)), expected (\(signature))"
      }
    }

    return found
  }

  /// The signature of each admitted command.
  static let signatures: [String: String] = {
    var signatures: [String: String] = [:]

    for (name, command) in table {
      if case .admitted(_, let signature) = command { signatures[name] = signature }
    }

    return signatures
  }()
}
