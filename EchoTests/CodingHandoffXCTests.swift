import XCTest

@testable import Echo

final class CodingHandoffXCTests: XCTestCase {
  /// What the app on the other end reads: `URLSearchParams` style, where "+" is a space.
  private func received(_ link: URL?) -> [String: String] {
    let query = link?.absoluteString.split(separator: "?", maxSplits: 1).last ?? ""
    var values: [String: String] = [:]
    for pair in query.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
      values[parts[0]] = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
    return values
  }

  func testTheTaskArrivesAsItWasSaid() {
    let task = "Fix the C++ build & add a test:\n100% of “main.swift?x=1#top”"
    let claude = CodingHandoff.claude.link(task: task, folder: "/Users/sam/code/my app")
    XCTAssertEqual(claude?.absoluteString.hasPrefix("claude://code/new?q="), true)
    XCTAssertEqual(received(claude), ["q": task, "folder": "/Users/sam/code/my app"])

    let codex = CodingHandoff.codex.link(task: task, folder: "/Users/sam/code/my app")
    XCTAssertEqual(codex?.absoluteString.hasPrefix("codex://new?prompt="), true)
    XCTAssertEqual(received(codex), ["prompt": task, "path": "/Users/sam/code/my app"])
  }

  func testTheFolderIsOptionalAndAlwaysAbsolute() {
    XCTAssertEqual(received(CodingHandoff.claude.link(task: "Tidy up", folder: "")), ["q": "Tidy up"])
    let path = received(CodingHandoff.codex.link(task: "Tidy up", folder: "~/code"))["path"]
    XCTAssertEqual(path, NSHomeDirectory() + "/code")
  }

  func testOnlyTheAppsHaveALink() {
    XCTAssertNil(CodingHandoff.off.link(task: "Tidy up", folder: ""))
    XCTAssertNil(CodingHandoff.script.link(task: "Tidy up", folder: ""))
  }
}
