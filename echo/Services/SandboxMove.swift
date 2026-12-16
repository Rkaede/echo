import AppKit

/// Echo up to 0.0.7 ran in the App Sandbox, which kept its files and preferences in a container
/// of their own. This copies them to where Echo reads them now, once, and leaves the container as
/// it was. On the same disk APFS clones the files, so even a large history takes no time or space.
///
/// Echo left the sandbox because macOS does not let a sandboxed app read other apps through
/// Accessibility, which learning from edits and reading the screen both need.
struct SandboxMove {
  /// The container's `Data` folder.
  let container: URL
  /// Where Echo keeps its files now.
  let dataFolder: URL
  let bundleID: String
  let defaults: UserDefaults

  private let files = FileManager.default

  /// A file rather than a preference, so clearing the preferences cannot bring old data back.
  private var marker: URL { dataFolder.appendingPathComponent(".moved-from-sandbox") }
  private var staging: URL { dataFolder.appendingPathComponent(".moving-from-sandbox") }

  /// Runs at launch, before anything reads a preference or opens the database.
  @MainActor
  static func runAtLaunch() {
    let container = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Containers/\(DataFolder.bundleID)/Data", isDirectory: true)
    let move = SandboxMove(
      container: container, dataFolder: DataFolder.url, bundleID: DataFolder.bundleID,
      defaults: .standard)
    do {
      try move.run()
    } catch {
      move.report(error)
    }
  }

  func run() throws {
    guard try !exists(marker) else { return }
    try files.createDirectory(at: dataFolder, withIntermediateDirectories: true)
    if try exists(container) {
      try moveFiles()
      try movePreferences()
    }
    try finish()
  }

  /// Copies everything before putting any of it in place, so a copy that fails leaves nothing half
  /// done and the next launch starts again.
  private func moveFiles() throws {
    if try exists(staging) { try files.removeItem(at: staging) }
    try files.createDirectory(at: staging, withIntermediateDirectories: true)

    let data = container.appendingPathComponent("Library/Application Support/Echo")
    if try exists(data) {
      for item in try files.contentsOfDirectory(at: data, includingPropertiesForKeys: nil) {
        try files.copyItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
      }
    }
    // Notes used to be kept with the temporary files.
    let notes = container.appendingPathComponent("tmp/echo/notes")
    if try exists(notes) {
      try files.copyItem(at: notes, to: staging.appendingPathComponent("notes"))
    }

    for item in try files.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
      let destination = dataFolder.appendingPathComponent(item.lastPathComponent)
      if try exists(destination) { try setAside(destination) }
      try files.moveItem(at: item, to: destination)
    }
    try files.removeItem(at: staging)
  }

  private func movePreferences() throws {
    let plist = container.appendingPathComponent("Library/Preferences/\(bundleID).plist")
    guard try exists(plist) else { return }
    let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
    for (key, value) in saved as? [String: Any] ?? [:] {
      defaults.set(value, forKey: key)
    }
  }

  private func finish() throws {
    try files.createDirectory(at: dataFolder, withIntermediateDirectories: true)
    try Data().write(to: marker)
  }

  /// Renames a file that is in the way. Nothing is deleted.
  private func setAside(_ url: URL) throws {
    var name = "\(url.lastPathComponent) (before move)"
    var number = 2
    while try exists(url.deletingLastPathComponent().appendingPathComponent(name)) {
      name = "\(url.lastPathComponent) (before move \(number))"
      number += 1
    }
    try files.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
  }

  /// Unlike `fileExists`, tells a missing file from one Echo is not allowed to look at: treating
  /// the second as the first would start an empty history.
  private func exists(_ url: URL) throws -> Bool {
    do {
      _ = try files.attributesOfItem(atPath: url.path)
      return true
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return false
    }
  }

  @MainActor
  private func report(_ error: Error) {
    let alert = NSAlert()
    alert.messageText = "Echo could not move your history and settings"
    alert.informativeText =
      "They are safe in \((container.path as NSString).abbreviatingWithTildeInPath). Quit and open Echo again to retry.\n\n\(error.localizedDescription)"
    alert.addButton(withTitle: "Quit")
    alert.addButton(withTitle: "Start Without Them")
    NSApplication.shared.activate()
    guard alert.runModal() == .alertSecondButtonReturn else { exit(0) }
    try? finish()
  }
}
