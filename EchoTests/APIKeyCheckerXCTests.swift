import XCTest

@testable import Echo

/// Reads replies in the shapes the services sent when asked with a key they do not know.
final class APIKeyCheckerXCTests: XCTestCase {
  func testUnknownKeyIsRejectedByEveryService() {
    let replies: [APIKeyService: String] = [
      .openRouter: #"{"error":{"message":"User not found.","code":401}}"#,
      .groq: #"{"error":{"message":"Invalid API Key","code":"invalid_api_key"}}"#,
      .elevenLabs: #"{"detail":{"type":"authentication_error","status":"invalid_api_key"}}"#,
      .anthropic: #"{"type":"error","error":{"type":"authentication_error"}}"#,
    ]
    for service in APIKeyService.allCases {
      let body = Data((replies[service] ?? "").utf8)
      XCTAssertEqual(
        APIKeyChecker.result(status: 401, body: body, service: service),
        .rejected("\(service.displayName) did not accept this key"))
    }
  }

  func testScopedElevenLabsKeyThatCannotReadTheAccountIsValid() {
    let body = Data(#"{"detail":{"status":"missing_permissions","message":"user_read"}}"#.utf8)
    XCTAssertEqual(APIKeyChecker.result(status: 401, body: body, service: .elevenLabs), .valid)
  }

  func testServiceTroubleSaysNothingAboutTheKey() {
    for status in [429, 500, 503] {
      guard case .unknown = APIKeyChecker.result(status: status, body: Data(), service: .groq)
      else { return XCTFail("\(status) should not judge the key") }
    }
  }
}
