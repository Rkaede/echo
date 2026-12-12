import Foundation
import XCTest

@testable import Echo

/// Answers transcription requests locally, after a delay chosen per request, so overlapping
/// requests finish out of order. No network.
final class StubTranscriptionProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let delay = Double(request.value(forHTTPHeaderField: "X-Test-Delay") ?? "0") ?? 0
    let tag = request.value(forHTTPHeaderField: "X-Test-Tag") ?? ""
    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
      let body = Data(#"{"text":"part \#(tag)"}"#.utf8)
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

final class APIClientSessionXCTests: XCTestCase {
  private func makeClient() -> APIClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubTranscriptionProtocol.self]
    return APIClient(session: URLSession(configuration: configuration))
  }

  func testOverlappingRequestsShareTheSessionButNotTheirResultsOrTiming() async throws {
    let client = makeClient()
    func request(_ tag: Int, delay: Double) -> URLRequest {
      var request = URLRequest(url: URL(string: "https://api.example.test/audio/transcriptions")!)
      request.httpMethod = "POST"
      request.setValue("\(tag)", forHTTPHeaderField: "X-Test-Tag")
      request.setValue("\(delay)", forHTTPHeaderField: "X-Test-Delay")
      request.httpBody = Data(repeating: UInt8(tag), count: 1024)
      return request
    }

    // The slow one starts first and finishes last.
    async let slow = client.send(request(1, delay: 0.3))
    async let fast = client.send(request(2, delay: 0.01))
    let (slowResult, fastResult) = try await (slow, fast)

    XCTAssertEqual(String(decoding: slowResult.0, as: UTF8.self), #"{"text":"part 1"}"#)
    XCTAssertEqual(String(decoding: fastResult.0, as: UTF8.self), #"{"text":"part 2"}"#)
    // Each request has its own metrics, so one cannot report the other's duration.
    if let slowTiming = slowResult.2, let fastTiming = fastResult.2 {
      XCTAssertGreaterThan(slowTiming.total, fastTiming.total)
    }
  }

  func testTheSessionIsLongLivedAndStoresNothing() {
    let client = APIClient.shared
    XCTAssertTrue(client.session === APIClient.shared.session)
    let configuration = client.session.configuration
    XCTAssertNil(configuration.urlCache)
    XCTAssertNil(configuration.urlCredentialStorage)
    XCTAssertNil(configuration.httpCookieStorage)
    XCTAssertFalse(configuration.httpShouldSetCookies)
  }

  func testHTTPTimingLogsPhasesWithoutContent() {
    let timing = HTTPRequestTiming(
      domainLookup: 0.01, connect: 0.02, secureConnection: 0.03, requestTransfer: 0.04,
      waiting: 0.5, responseTransfer: 0.006, total: 0.61, reusedConnection: false,
      networkProtocol: "h2")
    XCTAssertEqual(
      timing.logDescription,
      "reused=false proto=h2 dns=10ms connect=20ms tls=30ms send=40ms wait=500ms receive=6ms total=610ms")
  }
}
