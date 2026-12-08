import XCTest

@testable import Echo

final class AgentURLPolicyXCTests: XCTestCase {
  private func isPublic(_ string: String) -> Bool {
    URL(string: string).map(AgentURLPolicy.isPublicWebURL) ?? false
  }

  func testOrdinaryWebPagesAreAllowed() {
    for address in [
      "https://www.google.com/search?q=flights+to+lisbon",
      "http://example.co.uk/timetable",
      "https://8.8.8.8/",
      "https://news.ycombinator.com:443/item?id=1",
    ] {
      XCTAssertTrue(isPublic(address), address)
    }
  }

  func testTheMacAndTheLocalNetworkAreNot() {
    for address in [
      "http://localhost:3000/",
      "http://127.0.0.1:8080/admin",
      "http://192.168.1.1/",
      "http://10.0.0.5/",
      "http://172.20.1.1/",
      "http://100.100.20.3/",  // carrier-grade NAT, which Tailscale uses
      "http://169.254.169.254/latest/meta-data/",
      "http://[::1]/",
      "http://[fd00::1]/",
      "http://printer.local/",
      "http://router.lan/",
      "http://intranet/",
      "http://build.corp.internal/",
    ] {
      XCTAssertFalse(isPublic(address), address)
    }
  }

  func testAddressesWrittenToSlipPastAreNot() {
    for address in [
      "http://127.1/",
      "http://2130706433/",  // 127.0.0.1 as one number
      "http://0x7f.0.0.1/",
      "http://0177.0.0.1/",
      "https://example.com@127.0.0.1/",
      "https://user:secret@example.com/",
    ] {
      XCTAssertFalse(isPublic(address), address)
    }
  }

  func testOnlyWebAndMailLinksCanBeOpened() throws {
    XCTAssertTrue(AgentURLPolicy.isOpenable(try XCTUnwrap(URL(string: "https://www.tap.pt/"))))
    XCTAssertTrue(
      AgentURLPolicy.isOpenable(try XCTUnwrap(URL(string: "mailto:priya@example.com?subject=Hi"))))
    for address in [
      "file:///Applications/Calculator.app", "shortcuts://run-shortcut?name=Delete%20All",
      "ssh://host", "http://localhost/",
    ] {
      XCTAssertFalse(AgentURLPolicy.isOpenable(try XCTUnwrap(URL(string: address))), address)
    }
  }

  func testPrivateIPv6RangesAreNotPublic() {
    func bytes(_ address: String) -> [UInt8] {
      var storage = in6_addr()
      XCTAssertEqual(inet_pton(AF_INET6, address, &storage), 1, address)
      return withUnsafeBytes(of: storage) { Array($0) }
    }

    XCTAssertTrue(AgentURLPolicy.isPublicIPv6(bytes("2606:4700:4700::1111")))
    for address in ["::1", "::", "fe80::1", "fd12:3456::1", "ff02::1", "::ffff:192.168.1.1"] {
      XCTAssertFalse(AgentURLPolicy.isPublicIPv6(bytes(address)), address)
    }
    XCTAssertTrue(AgentURLPolicy.isPublicIPv6(bytes("::ffff:8.8.8.8")))
  }
}

final class AgentReadableTextXCTests: XCTestCase {
  func testAPageIsReducedToItsText() {
    let html = """
      <html><head><title>Flights</title><script>var tracking = "<p>not text</p>";</script></head>
      <body>
        <h1>Flights to Lisbon</h1>
        <p>From $89 &amp; up,<br>direct only</p>
        <style>.price { color: red; }</style>
        <ul><li>TAP, 07:10</li><li>easyJet, 13:45</li></ul>
        <!-- <p>hidden</p> -->
      </body></html>
      """

    XCTAssertEqual(
      AgentTools.readableText(fromHTML: html),
      "Flights to Lisbon\nFrom $89 & up,\ndirect only\nTAP, 07:10\neasyJet, 13:45")
  }
}
