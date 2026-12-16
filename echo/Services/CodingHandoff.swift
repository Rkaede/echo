import AppKit

/// Where an agent sends a programming task. Claude and Codex open with the task typed in and wait
/// for the user to send it; the script runs on its own and reports back.
enum CodingHandoff: String, CaseIterable, Identifiable {
  case off
  case claude
  case codex
  case script

  var id: String { rawValue }

  var label: String {
    switch self {
    case .off: return "Off"
    case .claude: return "Claude"
    case .codex: return "Codex"
    case .script: return "My own script"
    }
  }

  /// Claude cuts a longer one short. https://support.claude.com/en/articles/14729294
  static let maxTaskCharacters = 14_000

  /// The link that starts a new coding session with the task typed in, or nil for the choices
  /// that do not open an app.
  func link(task: String, folder: String) -> URL? {
    let base: String
    let names: (task: String, folder: String)
    switch self {
    case .off, .script: return nil
    case .claude: (base, names) = ("claude://code/new", ("q", "folder"))
    case .codex: (base, names) = ("codex://new", ("prompt", "path"))
    }
    var link = "\(base)?\(names.task)=\(Self.encode(task))"
    if !folder.isEmpty {
      link += "&\(names.folder)=\(Self.encode((folder as NSString).expandingTildeInPath))"
    }
    return URL(string: link)
  }

  /// Whether an app on this Mac opens the link. The choices that open none need nothing installed.
  var isInstalled: Bool {
    guard let link = link(task: "", folder: "") else { return true }
    return NSWorkspace.shared.urlForApplication(toOpen: link) != nil
  }

  /// `URLComponents` leaves "+" as it is, which many apps read back as a space.
  private static func encode(_ text: String) -> String {
    let unreserved = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }
}
