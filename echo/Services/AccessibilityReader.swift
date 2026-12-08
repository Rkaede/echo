import ApplicationServices
import Foundation

/// Reads text from other apps' windows through the Accessibility API, which Echo is already
/// allowed to use for pasting.
///
/// Every call waits on the app being read, so call these from a background task. A short
/// messaging timeout stops a hung app from holding one up.
enum AccessibilityReader {
  /// A text field and what it holds.
  struct Field {
    let element: AXUIElement
    let value: String?
    let selectedText: String?
    /// The insertion point, or the end of the selection, in UTF-16 units.
    let cursor: Int?
    let isSecure: Bool
  }

  /// What `read(pid:)` found in an app's focused window.
  struct WindowText {
    var windowTitle: String?
    var field: Field?
    var visibleText: String?
  }

  static var isAllowed: Bool { AXIsProcessTrusted() }

  /// How long one call may wait for the other app, in seconds.
  private static let messagingTimeout: Float = 0.4
  /// Limits on walking a window for its text.
  private static let maxElements = 2_500
  private static let maxCharacters = 20_000
  private static let walkBudget: TimeInterval = 0.7

  private static let textRoles: Set<String> = [
    kAXStaticTextRole, kAXTextAreaRole, kAXTextFieldRole,
  ]

  static func application(_ pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, messagingTimeout)
    // Electron apps only publish their window contents once an assistive app asks for them.
    // Other apps ignore the attribute.
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    return app
  }

  /// The text field with keyboard focus in an app, if it has one.
  static func focusedField(pid: pid_t) -> Field? {
    guard let element = element(application(pid), kAXFocusedUIElementAttribute) else {
      return nil
    }
    return field(element)
  }

  /// Reads a field again. The element stays valid after focus moves on, until the app
  /// removes the field.
  static func field(_ element: AXUIElement) -> Field {
    let role = string(element, kAXRoleAttribute)
    let subrole = string(element, kAXSubroleAttribute)
    let isSecure = role == "AXSecureTextField" || subrole == kAXSecureTextFieldSubrole
    guard !isSecure else {
      return Field(element: element, value: nil, selectedText: nil, cursor: nil, isSecure: true)
    }
    return Field(
      element: element,
      value: string(element, kAXValueAttribute),
      selectedText: string(element, kAXSelectedTextAttribute),
      cursor: selectedRange(element).map { $0.location + $0.length },
      isSecure: false)
  }

  /// The focused window's title, focused field and visible text.
  static func read(pid: pid_t) -> WindowText {
    let app = application(pid)
    var result = WindowText()
    let focused = element(app, kAXFocusedUIElementAttribute)
    if let focused {
      let field = field(focused)
      // Only a text field's value is the user's writing; a focused list or web page has none.
      if field.isSecure || field.value != nil { result.field = field }
    }
    guard let window = element(app, kAXFocusedWindowAttribute) else { return result }
    result.windowTitle = string(window, kAXTitleAttribute)
    result.visibleText = visibleText(in: window, excluding: result.field?.element)
    return result
  }

  // MARK: - Attributes

  static func string(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
    else { return nil }
    return value as? String
  }

  static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
      let value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  static func selectedRange(_ element: AXUIElement) -> NSRange? {
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value)
        == .success,
      let value, CFGetTypeID(value) == AXValueGetTypeID()
    else { return nil }
    var range = CFRange()
    guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0 else {
      return nil
    }
    return NSRange(location: range.location, length: range.length)
  }

  private static func frame(_ value: Any?) -> CGRect? {
    guard let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
    var rect = CGRect.zero
    return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
  }

  // MARK: - Window text

  /// The text a window shows, top to bottom. Anything scrolled out of view is left out, and
  /// so is `excluded`, the focused field, which is reported on its own.
  private static func visibleText(in window: AXUIElement, excluding excluded: AXUIElement?)
    -> String?
  {
    let attributes =
      [kAXRoleAttribute, kAXValueAttribute, kAXChildrenAttribute, "AXFrame"] as CFArray
    let windowFrame = frame(copyValue(window, "AXFrame"))
    let deadline = Date().addingTimeInterval(walkBudget)

    var lines: [String] = []
    var characters = 0
    var visited = 0
    // Depth first, with children pushed in reverse so they are read in order.
    var stack: [AXUIElement] = [window]

    while let element = stack.popLast() {
      visited += 1
      if visited > maxElements || characters > maxCharacters || Date() > deadline { break }

      var values: CFArray?
      guard
        AXUIElementCopyMultipleAttributeValues(
          element, attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
        let fetched = values as? [Any], fetched.count == 4
      else { continue }

      // An element that lies wholly outside the window is scrolled out of view, and so is
      // everything inside it.
      if let windowFrame, let elementFrame = frame(fetched[3]),
        elementFrame.width > 0, elementFrame.height > 0, !elementFrame.intersects(windowFrame)
      {
        continue
      }

      if let role = fetched[0] as? String, textRoles.contains(role),
        let text = fetched[1] as? String, !text.isEmpty,
        excluded.map({ !CFEqual($0, element) }) ?? true
      {
        lines.append(text)
        characters += text.count
      }

      if let children = fetched[2] as? [AXUIElement] {
        stack.append(contentsOf: children.reversed())
      }
    }

    let text = ScreenContext.tidy(lines)
    return text.isEmpty ? nil : text
  }

  private static func copyValue(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
    else { return nil }
    return value
  }
}
