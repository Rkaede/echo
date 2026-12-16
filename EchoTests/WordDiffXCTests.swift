import XCTest

@testable import Echo

final class WordDiffXCTests: XCTestCase {
  func testReplacedWordsStandBesideTheWordsTheyReplaced() {
    XCTAssertEqual(
      WordDiff.parts(old: "Ask Cory about the grok key.", new: "Ask Corey about the Groq key."),
      [
        .init(change: .same, text: "Ask"),
        .init(change: .removed, text: " Cory"), .init(change: .added, text: " Corey"),
        .init(change: .same, text: " about the"),
        .init(change: .removed, text: " grok"), .init(change: .added, text: " Groq"),
        .init(change: .same, text: " key."),
      ])
  }

  func testAReplacedFirstWordDoesNotRunIntoItsReplacement() {
    let parts = WordDiff.parts(old: "Their is one left", new: "There is one left")
    XCTAssertEqual(parts.map(\.text).joined(), "Their There is one left")
  }

  func testPunctuationAloneIsAChange() {
    XCTAssertEqual(
      WordDiff.parts(old: "Is it ready.", new: "Is it ready?"),
      [
        .init(change: .same, text: "Is it ready"),
        .init(change: .removed, text: "."), .init(change: .added, text: "?"),
      ])
  }

  func testLongUnchangedStretchesAreCut() {
    let filler = (1...30).map { "w\($0)" }.joined(separator: " ")
    let parts = WordDiff.parts(
      old: "\(filler) red \(filler) cat", new: "\(filler) blue \(filler) dog", context: 2)
    XCTAssertEqual(
      parts.map(\.text).joined(), "… w29 w30 red blue w1 w2 … w29 w30 cat dog")
    XCTAssertEqual(parts.filter { $0.change == .skipped }.count, 2)
  }

  func testAddedTextAtTheEnd() {
    XCTAssertEqual(
      WordDiff.parts(old: "See you then", new: "See you then, thanks"),
      [.init(change: .same, text: "See you then"), .init(change: .added, text: ", thanks")])
  }
}
