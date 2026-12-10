import BrowserModel
import Foundation
import Synchronization

/// Fetches a subscription with `URLSession`. This is the browser's first network client of its own,
/// so it treats the server as hostile.
///
/// The session is ephemeral and keeps nothing. It stores no cookie, offers no credential, and reads
/// and writes no cache. Every redirect goes through the address policy, so a redirect never lowers
/// the scheme, and at most `ContentBlockingBounds.maxRedirects` are followed. The body is counted on
/// decoded bytes as it streams, so a compressed body cannot get past the bound. An authentication
/// challenge other than the server's certificate is refused, and the certificate is judged by the
/// system alone.
///
/// Every delegate call runs on a queue of the job's own. Nothing here touches the main thread.
public struct URLSessionContentFetcher: ContentBlockingFetching {
  private let policy: SubscriptionURLPolicy

  public init(policy: SubscriptionURLPolicy = .httpsOnly) {
    self.policy = policy
  }

  public func fetch(
    _ request: SubscriptionRequest
  ) async throws(SubscriptionFetchError) -> SubscriptionResponse {
    guard policy.allows(redirectTo: request.url) else {
      throw .refused("The address is not allowed.")
    }

    let job = FetchJob(request: request, policy: policy)

    let result = await withTaskCancellationHandler {
      await job.run()
    } onCancel: {
      job.cancel()
    }

    return try result.get()
  }
}

private final class FetchJob: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private struct State {
    var continuation:
      CheckedContinuation<Result<SubscriptionResponse, SubscriptionFetchError>, Never>?
    var task: URLSessionTask?
    var session: URLSession?
    var body = Data()
    var head: HTTPURLResponse?
    var redirects = 0
    var failure: SubscriptionFetchError?
    var cancelled = false
    var finished = false
  }

  private let request: SubscriptionRequest
  private let policy: SubscriptionURLPolicy
  private let state = Mutex(State())

  init(request: SubscriptionRequest, policy: SubscriptionURLPolicy) {
    self.request = request
    self.policy = policy
  }

  func run() async -> Result<SubscriptionResponse, SubscriptionFetchError> {
    await withCheckedContinuation { continuation in
      let configuration = URLSessionConfiguration.ephemeral

      configuration.httpCookieStorage = nil
      configuration.httpCookieAcceptPolicy = .never
      configuration.httpShouldSetCookies = false
      configuration.urlCredentialStorage = nil
      configuration.urlCache = nil
      configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
      configuration.waitsForConnectivity = false
      configuration.timeoutIntervalForRequest = ContentBlockingBounds.fetchIdleSeconds
      configuration.timeoutIntervalForResource = ContentBlockingBounds.fetchSeconds

      let queue = OperationQueue()

      queue.maxConcurrentOperationCount = 1
      queue.name = "dev.uniterm.content-blocking-fetch"

      let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)

      var urlRequest = URLRequest(
        url: request.url, cachePolicy: .reloadIgnoringLocalCacheData,
        timeoutInterval: ContentBlockingBounds.fetchIdleSeconds)

      urlRequest.httpShouldHandleCookies = false
      urlRequest.setValue(
        "application/json, text/plain;q=0.9, */*;q=0.1", forHTTPHeaderField: "Accept")

      if let etag = request.etag { urlRequest.setValue(etag, forHTTPHeaderField: "If-None-Match") }

      if let modified = request.modified {
        urlRequest.setValue(modified, forHTTPHeaderField: "If-Modified-Since")
      }

      let task = session.dataTask(with: urlRequest)

      let cancelled = state.withLock { state -> Bool in
        state.continuation = continuation
        state.session = session
        state.task = task

        return state.cancelled
      }

      if cancelled {
        finish(.failure(.cancelled))
        task.cancel()
      } else {
        task.resume()
      }
    }
  }

  func cancel() {
    let task = state.withLock { state -> URLSessionTask? in
      state.cancelled = true

      return state.task
    }

    task?.cancel()
  }

  private func finish(_ result: Result<SubscriptionResponse, SubscriptionFetchError>) {
    let taken = state.withLock {
      state -> (
        CheckedContinuation<Result<SubscriptionResponse, SubscriptionFetchError>, Never>,
        URLSession?
      )? in
      guard !state.finished, let continuation = state.continuation else { return nil }

      state.finished = true
      state.continuation = nil

      return (continuation, state.session)
    }

    guard let (continuation, session) = taken else { return }

    session?.invalidateAndCancel()
    continuation.resume(returning: result)
  }

  private func fail(_ failure: SubscriptionFetchError, cancelling task: URLSessionTask) {
    state.withLock { state in
      if state.failure == nil { state.failure = failure }
    }

    task.cancel()
  }

  // MARK: URLSessionDataDelegate

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    let hops = state.withLock { state -> Int in
      state.redirects += 1

      return state.redirects
    }

    guard hops <= ContentBlockingBounds.maxRedirects else {
      fail(.refused("The server redirected too many times."), cancelling: task)
      completionHandler(nil)

      return
    }

    guard let target = request.url, policy.allows(redirectTo: target) else {
      fail(.refused("The server redirected to an address that is not allowed."), cancelling: task)
      completionHandler(nil)

      return
    }

    completionHandler(request)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    if response.expectedContentLength > Int64(request.maxBytes) {
      fail(.tooLarge, cancelling: dataTask)
      completionHandler(.cancel)

      return
    }

    state.withLock { $0.head = response as? HTTPURLResponse }

    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let over = state.withLock { state -> Bool in
      guard state.body.count + data.count <= request.maxBytes else { return true }

      state.body.append(data)

      return false
    }

    if over { fail(.tooLarge, cancelling: dataTask) }
  }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    answer(challenge, completionHandler)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    answer(challenge, completionHandler)
  }

  private func answer(
    _ challenge: URLAuthenticationChallenge,
    _ completionHandler: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
      completionHandler(.performDefaultHandling, nil)
    } else {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    let (failure, head, body, cancelled) = state.withLock { state in
      (state.failure, state.head, state.body, state.cancelled)
    }

    if let failure {
      finish(.failure(failure))
    } else if cancelled {
      finish(.failure(.cancelled))
    } else if let error {
      finish(.failure(.failed(Self.describe(error))))
    } else if let head {
      finish(
        .success(
          SubscriptionResponse(
            status: head.statusCode, body: body, etag: head.value(forHTTPHeaderField: "ETag"),
            modified: head.value(forHTTPHeaderField: "Last-Modified"),
            retryAfter: head.value(forHTTPHeaderField: "Retry-After"))))
    } else {
      finish(.failure(.failed("The server sent no response.")))
    }
  }

  private static func describe(_ error: any Error) -> String {
    let code = (error as? URLError)?.code

    switch code {
    case .timedOut: return "The server did not answer in time."
    case .cancelled: return "The request was cancelled."
    case .serverCertificateUntrusted, .secureConnectionFailed, .serverCertificateHasBadDate,
      .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
      return "The server's certificate was not accepted."
    case .userCancelledAuthentication: return "The server asked for a login."
    default: return (error as NSError).localizedDescription
    }
  }
}
