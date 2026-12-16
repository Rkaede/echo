import Foundation

/// Where Echo keeps its history, recordings, notes and logs.
enum DataFolder {
  static let bundleID = Bundle.main.bundleIdentifier ?? "io.littlecove.echo"

  /// Named after the bundle ID, so the development build has its own and neither shares one with
  /// another app called Echo.
  static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent(bundleID, isDirectory: true)
}
