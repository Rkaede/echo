import Foundation
import Testing

@testable import Echo

@MainActor
@Suite("Deleting entries from an exported note")
struct NoteDocumentTests {
  @Test func deletingRewritesTheFilesAndRefreshesTheSummaryFromWhatIsLeft() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let document: NoteDocument = fixture.document

    document.deleteEntry(id: document.entries[1].id)

    // The files change at once; the summary follows.
    var html = try fixture.html()
    #expect(!html.contains("Drop the second idea."))
    #expect(html.contains("Updating the cleaned-up version"))
    #expect(!(try fixture.markdown()).contains("Drop the second idea."))
    #expect(fixture.changes == 1)

    await document.waitForRefresh()
    #expect(fixture.requests == ["Keep the toolbar visible.\n\nRename the export button."])
    html = try fixture.html()
    #expect(html.contains("<div class=\"change-title\">Summary of 2 entries</div>"))
    #expect(html.contains("Cleaned 2 entries"))
    #expect(!html.contains("Updating the cleaned-up version"))
    #expect(fixture.changes == 2)
  }

  @Test func undoPutsEntriesBackInTheirPlaces() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let document: NoteDocument = fixture.document
    let original = document.entries.map(\.text)

    document.deleteEntry(id: document.entries[0].id)
    document.deleteEntry(id: document.entries[1].id)
    #expect(document.entries.map(\.text) == ["Drop the second idea."])
    #expect(document.canUndo)

    document.undoDelete()
    document.undoDelete()
    #expect(document.entries.map(\.text) == original)
    #expect(!document.canUndo)
    #expect(!(try fixture.html()).contains("id=\"undo-delete\""))
  }

  @Test func deletingSeveralInARowAsksForOneSummary() async throws {
    let fixture = try Fixture(refreshDelay: .milliseconds(200))
    defer { fixture.cleanUp() }
    let document: NoteDocument = fixture.document

    document.deleteEntry(id: document.entries[0].id)
    document.deleteEntry(id: document.entries[0].id)
    await document.waitForRefresh()

    #expect(fixture.requests == ["Rename the export button."])
  }

  @Test func deletingEveryEntryAsksForNothingAndKeepsTheTitle() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let document: NoteDocument = fixture.document

    for entry in document.entries { document.deleteEntry(id: entry.id) }
    await document.waitForRefresh()

    #expect(fixture.requests.isEmpty)
    let html = try fixture.html()
    #expect(html.contains("Every entry has been deleted."))
    #expect(html.contains("<div class=\"change-title\">Toolbar Changes</div>"))
  }

  @Test func closingRemovesOnlyTheScreenshotsOfDeletedEntries() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let document: NoteDocument = fixture.document

    document.deleteEntry(id: document.entries[0].id)
    // Still there while the deletion can be undone.
    #expect(fixture.imageExists("screenshot-1.png"))
    document.close()

    #expect(!fixture.imageExists("screenshot-1.png"))
    #expect(fixture.imageExists("screenshot-3.png"))
  }

  @Test func pageSizesScreenshotsFromTheirPNGHeader() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try fixture.document.write()

    #expect(try fixture.html().contains("src=\"images/screenshot-1.png\" alt=\"Screenshot\" width=\"1\" height=\"1\""))
  }

  @MainActor
  private final class Fixture {
    static let png = Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
    )!

    let directory: URL
    private(set) var document: NoteDocument!
    var requests: [String] = []
    var changes = 0

    init(refreshDelay: Duration = .zero) throws {
      directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("note-document-tests-\(UUID().uuidString)", isDirectory: true)
      let images = directory.appendingPathComponent("images", isDirectory: true)
      try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
      for name in ["screenshot-1.png", "screenshot-3.png"] {
        try Self.png.write(to: images.appendingPathComponent(name))
      }

      let start = Date(timeIntervalSince1970: 1_796_000_000)
      document = NoteDocument(
        directory: directory,
        startedAt: start,
        entries: [
          NoteEntry(timestamp: start.addingTimeInterval(20), text: "Keep the toolbar visible.",
                    screenshotFileName: "screenshot-1.png"),
          NoteEntry(timestamp: start.addingTimeInterval(65), text: "Drop the second idea.",
                    screenshotFileName: nil),
          NoteEntry(timestamp: start.addingTimeInterval(140), text: "Rename the export button.",
                    screenshotFileName: "screenshot-3.png"),
        ],
        summary: NoteSummary(cleanedText: "Cleaned 3 entries", changeTitle: "Toolbar Changes"),
        refreshDelay: refreshDelay,
        summarize: { [unowned self] transcript in
          requests.append(transcript)
          let count = transcript.components(separatedBy: "\n\n").count
          return NoteSummary(cleanedText: "Cleaned \(count) entries", changeTitle: "Summary of \(count) entries")
        }
      )
      document.onChange = { [unowned self] in changes += 1 }
    }

    func html() throws -> String { try String(contentsOf: document.htmlURL, encoding: .utf8) }
    func markdown() throws -> String { try String(contentsOf: document.markdownURL, encoding: .utf8) }

    func imageExists(_ name: String) -> Bool {
      FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("images").appendingPathComponent(name).path)
    }

    func cleanUp() {
      document.close()
      try? FileManager.default.removeItem(at: directory)
    }
  }
}
