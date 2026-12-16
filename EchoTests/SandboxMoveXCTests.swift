import XCTest

@testable import Echo

/// Moves a made-up container in a temporary folder.
final class SandboxMoveXCTests: XCTestCase {
  private var root: URL!
  private var defaults: UserDefaults!
  private let suite = "SandboxMoveXCTests"
  private let files = FileManager.default

  private var container: URL { root.appendingPathComponent("container/Data") }
  private var dataFolder: URL { root.appendingPathComponent("support/io.example.echo") }

  override func setUpWithError() throws {
    root = files.temporaryDirectory.appendingPathComponent("sandbox-move-\(UUID().uuidString)")
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defaults = UserDefaults(suiteName: suite)
    defaults.removePersistentDomain(forName: suite)
  }

  override func tearDownWithError() throws {
    defaults.removePersistentDomain(forName: suite)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    try files.removeItem(at: root)
  }

  private func write(_ text: String, to url: URL) throws {
    try files.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private func read(_ path: String) -> String? {
    try? String(contentsOf: dataFolder.appendingPathComponent(path), encoding: .utf8)
  }

  private func fillContainer() throws {
    let data = container.appendingPathComponent("Library/Application Support/Echo")
    try write("history", to: data.appendingPathComponent("echo.sqlite"))
    try write("unfinished", to: data.appendingPathComponent("echo.sqlite-journal"))
    try write("audio", to: data.appendingPathComponent("recordings/a.wav"))
    try write("note", to: container.appendingPathComponent("tmp/echo/notes/note-1/note.md"))
    let plist = container.appendingPathComponent("Library/Preferences/io.example.echo.plist")
    try write("", to: plist)
    try PropertyListSerialization.data(
      fromPropertyList: ["enableHistory": true, "agentKeyword": "Hey Echo"], format: .binary,
      options: 0
    ).write(to: plist)
  }

  private func move() throws {
    try SandboxMove(
      container: container, dataFolder: dataFolder, bundleID: "io.example.echo",
      defaults: defaults
    ).run()
  }

  func testEverythingIsCopiedAndTheContainerIsKept() throws {
    try fillContainer()
    try move()

    XCTAssertEqual(read("echo.sqlite"), "history")
    XCTAssertEqual(read("echo.sqlite-journal"), "unfinished")
    XCTAssertEqual(read("recordings/a.wav"), "audio")
    XCTAssertEqual(read("notes/note-1/note.md"), "note")
    XCTAssertTrue(defaults.bool(forKey: "enableHistory"))
    XCTAssertEqual(defaults.string(forKey: "agentKeyword"), "Hey Echo")
    XCTAssertFalse(
      files.fileExists(atPath: dataFolder.appendingPathComponent(".moving-from-sandbox").path))
    let old = container.appendingPathComponent("Library/Application Support/Echo/echo.sqlite")
    XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "history")
  }

  func testItHappensOnce() throws {
    try fillContainer()
    try move()
    try write("newer history", to: dataFolder.appendingPathComponent("echo.sqlite"))
    defaults.set("Computer", forKey: "agentKeyword")
    try move()
    XCTAssertEqual(read("echo.sqlite"), "newer history")
    XCTAssertEqual(defaults.string(forKey: "agentKeyword"), "Computer")
  }

  func testAFileInTheWayIsRenamedNotReplaced() throws {
    try fillContainer()
    try write("someone else's", to: dataFolder.appendingPathComponent("echo.sqlite"))
    try move()
    XCTAssertEqual(read("echo.sqlite"), "history")
    XCTAssertEqual(read("echo.sqlite (before move)"), "someone else's")
  }

  func testANewInstallHasNothingToMove() throws {
    try move()
    XCTAssertNil(read("echo.sqlite"))
    // A container that turns up later, from an old copy of Echo, is left alone.
    try fillContainer()
    try move()
    XCTAssertNil(read("echo.sqlite"))
  }

  func testAContainerThatCannotBeReadIsAnErrorAndCanBeRetried() throws {
    try fillContainer()
    let data = container.appendingPathComponent("Library/Application Support/Echo")
    try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: data.path)
    XCTAssertThrowsError(try move())
    XCTAssertNil(read("echo.sqlite"))

    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: data.path)
    try move()
    XCTAssertEqual(read("echo.sqlite"), "history")
  }
}
