import Foundation

/// The model-written parts of a note: the cleaned-up text and the change title. Either can be
/// missing when its request fails.
struct NoteSummary: Equatable {
  var cleanedText: String?
  var changeTitle: String?
}

/// An exported note that stays editable while its window is open. Deleting an entry rewrites
/// `note.md` and `note.html` straight away, then asks the model for a new cleaned-up text and
/// title from the entries that are left. Deletions can be undone until the note is closed,
/// so a deleted entry's screenshot is only removed then.
@MainActor
final class NoteDocument {
  let directory: URL
  let startedAt: Date
  private(set) var entries: [NoteEntry]
  private(set) var summary: NoteSummary
  /// True from a change until its new summary arrives.
  private(set) var isRefreshingSummary = false
  /// Called after the files on disk change.
  var onChange: (() -> Void)?

  private var deleted: [(index: Int, entry: NoteEntry)] = []
  private let summarize: @MainActor (String) async -> NoteSummary
  private let refreshDelay: Duration
  private var refreshTask: Task<Void, Never>?
  private let loggerCategory = "NoteDocument"

  var htmlURL: URL { directory.appendingPathComponent("note.html") }
  var markdownURL: URL { directory.appendingPathComponent("note.md") }
  var canUndo: Bool { !deleted.isEmpty }

  /// - Parameter refreshDelay: how long to wait after a change before asking for a new
  ///   summary, so deleting several entries in a row costs one request.
  init(
    directory: URL,
    startedAt: Date,
    entries: [NoteEntry],
    summary: NoteSummary,
    refreshDelay: Duration = .seconds(1.5),
    summarize: @escaping @MainActor (String) async -> NoteSummary
  ) {
    self.directory = directory
    self.startedAt = startedAt
    self.entries = entries
    self.summary = summary
    self.refreshDelay = refreshDelay
    self.summarize = summarize
  }

  /// Writes `note.md` and `note.html` for the current entries.
  func write() throws {
    // Screenshots are read on each write: the Copy HTML payload carries their bytes.
    var screenshots: [String: Data] = [:]
    for fileName in Set(entries.compactMap(\.screenshotFileName)) {
      do {
        screenshots[fileName] = try Data(contentsOf: imageURL(fileName))
      } catch {
        log("Could not embed note screenshot \(fileName): \(error)", category: loggerCategory, level: .warning)
      }
    }
    let markdown = NoteHTMLBuilder.renderMarkdown(entries: entries, startedAt: startedAt)
    let html = NoteHTMLBuilder.render(
      entries: entries,
      startedAt: startedAt,
      cleanedText: summary.cleanedText,
      markdownFilePath: markdownURL.path,
      changeTitle: summary.changeTitle,
      screenshots: screenshots,
      isRefreshingSummary: isRefreshingSummary,
      canUndo: canUndo
    )
    try markdown.write(to: markdownURL, atomically: true, encoding: .utf8)
    try html.write(to: htmlURL, atomically: true, encoding: .utf8)
  }

  func deleteEntry(id: UUID) {
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
    deleted.append((index, entries.remove(at: index)))
    entriesChanged()
  }

  func undoDelete() {
    guard let last = deleted.popLast() else { return }
    entries.insert(last.entry, at: min(last.index, entries.count))
    entriesChanged()
  }

  /// Waits for a pending summary refresh. For tests.
  func waitForRefresh() async {
    await refreshTask?.value
  }

  /// Ends editing: drops a pending refresh and removes the screenshots of deleted entries.
  func close() {
    refreshTask?.cancel()
    refreshTask = nil
    let kept = Set(entries.compactMap(\.screenshotFileName))
    for fileName in Set(deleted.compactMap(\.entry.screenshotFileName)).subtracting(kept) {
      try? FileManager.default.removeItem(at: imageURL(fileName))
    }
    deleted = []
  }

  private func imageURL(_ fileName: String) -> URL {
    directory.appendingPathComponent("images").appendingPathComponent(fileName)
  }

  private func entriesChanged() {
    refreshTask?.cancel()
    refreshTask = nil

    // An empty note has nothing to summarize; the title stays as it was.
    guard !entries.isEmpty else {
      isRefreshingSummary = false
      summary.cleanedText = nil
      save()
      return
    }

    isRefreshingSummary = true
    save()

    let transcript = NoteHTMLBuilder.plainTranscript(entries: entries)
    let delay = refreshDelay
    refreshTask = Task { [weak self] in
      if delay > .zero {
        try? await Task.sleep(for: delay)
      }
      guard !Task.isCancelled, let self else { return }
      let summary = await self.summarize(transcript)
      // A later change cancels this refresh and starts its own.
      guard !Task.isCancelled else { return }
      self.summary.cleanedText = summary.cleanedText
      self.summary.changeTitle = summary.changeTitle ?? self.summary.changeTitle
      self.isRefreshingSummary = false
      self.save()
    }
  }

  private func save() {
    do {
      try write()
      onChange?()
    } catch {
      log("Failed to rewrite note: \(error)", category: loggerCategory, level: .error)
    }
  }
}
