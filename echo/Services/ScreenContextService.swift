import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import Vision

/// Reads what is on screen in the app the user is dictating into.
///
/// Text comes from the Accessibility API first. When a window gives little that way (some
/// apps draw their own text) and Screen Recording is allowed, the window is captured and read
/// with on-device text recognition. The image never leaves the Mac and is not kept.
@MainActor
enum ScreenContextService {
  private static let loggerCategory = "ScreenContextService"

  /// Below this many characters of window text, the window is also read from a capture.
  private static let sparseTextCharacters = 80

  /// Apps whose windows are never read.
  private static let privateBundleIDs: Set<String> = [
    "com.1password.1password", "com.agilebits.onepassword7", "com.apple.keychainaccess",
    "com.apple.Passwords", "com.bitwarden.desktop", "com.lastpass.LastPass",
    "org.keepassxc.keepassxc", "com.dashlane.dashlanephonefinal",
  ]

  /// What `app` is showing, or nil when it must not or cannot be read.
  static func capture(app: NSRunningApplication?) async -> ScreenContext? {
    guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
      return nil
    }
    if let bundleID = app.bundleIdentifier, privateBundleIDs.contains(bundleID) {
      return nil
    }
    // On while a password field has focus, in any app.
    guard !IsSecureEventInputEnabled() else { return nil }

    let pid = app.processIdentifier
    var context = ScreenContext(appName: app.localizedName, bundleID: app.bundleIdentifier)
    let started = Date()

    if AccessibilityReader.isAllowed {
      let window = await Task.detached(priority: .userInitiated) {
        AccessibilityReader.read(pid: pid)
      }.value
      guard window.field?.isSecure != true else { return nil }
      context.windowTitle = window.windowTitle
      context.fieldText = window.field?.value
      context.selectedText = window.field?.selectedText
      context.visibleText = window.visibleText
    }

    var source = "accessibility"
    if (context.visibleText ?? "").count < sparseTextCharacters,
      ScreenshotService.hasScreenCapturePermission,
      let recognised = await recognisedText(inFrontWindowOf: pid)
    {
      context.visibleText = recognised
      source = "text recognition"
    }

    log(
      String(
        format: "Read %@ via %@ in %.0f ms: %d characters visible, %d in the field",
        app.localizedName ?? "app", source, Date().timeIntervalSince(started) * 1000,
        context.visibleText?.count ?? 0, context.fieldText?.count ?? 0),
      category: loggerCategory, level: .info)
    return context
  }

  // MARK: - Text recognition

  /// Captures an app's frontmost window and reads its text on device.
  private static func recognisedText(inFrontWindowOf pid: pid_t) async -> String? {
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
      guard let windowID = frontWindowID(of: pid),
        let window = content.windows.first(where: { $0.windowID == windowID })
      else { return nil }

      let configuration = SCStreamConfiguration()
      // Enough pixels to read small text, without the cost of a full 5K capture.
      let scale = min(2, 2_400 / max(window.frame.width, 1))
      configuration.width = Int(window.frame.width * scale)
      configuration.height = Int(window.frame.height * scale)
      configuration.showsCursor = false

      let image = try await SCScreenshotManager.captureImage(
        contentFilter: SCContentFilter(desktopIndependentWindow: window),
        configuration: configuration)
      let text = try await Task.detached(priority: .userInitiated) {
        try recognise(image)
      }.value
      return text.isEmpty ? nil : text
    } catch {
      log("Could not read the window from a capture: \(error)", category: loggerCategory, level: .warning)
      return nil
    }
  }

  /// The frontmost ordinary window of an app. `CGWindowListCopyWindowInfo` lists windows
  /// front to back, which ScreenCaptureKit does not promise.
  private static func frontWindowID(of pid: pid_t) -> CGWindowID? {
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    for window in windows {
      guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
        window[kCGWindowLayer as String] as? Int == 0,
        let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
        bounds["Width"] ?? 0 > 200, bounds["Height"] ?? 0 > 120,
        let number = window[kCGWindowNumber as String] as? CGWindowID
      else { continue }
      return number
    }
    return nil
  }

  /// The text in an image, top to bottom.
  nonisolated static func recognise(_ image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: image).perform([request])

    let lines = (request.results ?? []).compactMap { observation -> (box: CGRect, text: String)? in
      guard let best = observation.topCandidates(1).first else { return nil }
      return (observation.boundingBox, best.string)
    }
    return ScreenContext.tidy(readingOrder(lines).map(\.text))
  }

  /// Sorts recognised lines top to bottom, then left to right. Boxes are in Vision's unit
  /// space, with the origin at the bottom left. Lines within one percent of the image height
  /// count as the same row.
  nonisolated static func readingOrder(_ lines: [(box: CGRect, text: String)])
    -> [(box: CGRect, text: String)]
  {
    lines.sorted { a, b in
      let rowA = Int(((1 - a.box.midY) * 100).rounded())
      let rowB = Int(((1 - b.box.midY) * 100).rounded())
      return rowA == rowB ? a.box.minX < b.box.minX : rowA < rowB
    }
  }
}
