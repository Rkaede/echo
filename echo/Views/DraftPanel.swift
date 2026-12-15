import AppKit
import Combine
import SwiftUI

/// The draft Echo wrote, floating above the recording pill. It matches the pill: white, with
/// dark text, whatever the system appearance.
struct DraftView: View {
  static let width: CGFloat = 440

  let phase: DraftSession.Phase
  let text: String
  /// The draft shortcut as shown to the user, e.g. "⌃⌥D". Empty when none is set.
  let shortcutLabel: String
  let paste: () -> Void
  let dismiss: () -> Void

  var body: some View {
    Group {
      switch phase {
      case .hidden:
        EmptyView()
      case .drafting:
        status("Drafting", showsProgress: true)
      case .notice(let message):
        status(message, showsProgress: false)
      case .ready, .revising:
        draft
      }
    }
    .frame(width: Self.width)
    // Room for the shadow, which the panel would otherwise clip.
    .padding(.horizontal, 16)
    .padding(.top, 10)
    .padding(.bottom, 14)
  }

  private var draft: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(text)
        .font(.system(size: 13))
        .lineSpacing(3)
        .foregroundColor(Constants.Colors.text)
        .lineLimit(14)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(phase == .revising ? 0.35 : 1)

      HStack(spacing: 18) {
        if !shortcutLabel.isEmpty {
          hint(key: shortcutLabel, label: "Insert", action: paste)
        }
        hint(key: "fn", label: "Say a change", action: nil)
        hint(key: "esc", label: "Dismiss", action: dismiss)
        Spacer(minLength: 0)
        if phase == .revising {
          ProgressView()
            .controlSize(.small)
            // The panel is always light, whatever the system appearance.
            .environment(\.colorScheme, .light)
        }
      }
      // The same height with or without the spinner, so the panel does not jump.
      .frame(height: 16)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 16)
    .background(card)
  }

  private func status(_ message: String, showsProgress: Bool) -> some View {
    HStack(spacing: 8) {
      if showsProgress {
        ProgressView()
          .controlSize(.small)
          .environment(\.colorScheme, .light)
      }
      Text(message)
        .font(.system(size: 12, weight: .medium))
        .foregroundColor(Constants.Colors.text)
        .lineLimit(1)
    }
    .padding(.horizontal, 16)
    .frame(height: Constants.Overlay.activeHeight)
    .background(
      Capsule()
        .fill(Constants.Colors.bg)
        .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
        // Drawn inside the edge: a centred stroke is cut off where it leaves the shape's frame.
        .overlay(Capsule().strokeBorder(Color.gray.opacity(0.3), lineWidth: 1))
    )
    .frame(maxWidth: .infinity)
  }

  private var card: some View {
    RoundedRectangle(cornerRadius: 16, style: .continuous)
      .fill(Constants.Colors.bg)
      .shadow(color: Color.black.opacity(0.2), radius: 8, x: 0, y: 3)
      .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(Color.gray.opacity(0.3), lineWidth: 1))
  }

  /// A key and what it does. With an action it is also a button, for the mouse.
  @ViewBuilder
  private func hint(key: String, label: String, action: (() -> Void)?) -> some View {
    let content = HStack(spacing: 5) {
      Text(key)
        .font(.system(size: 11, weight: .semibold))
        .foregroundColor(Constants.Colors.text)
      Text(label)
        .font(.system(size: 11))
        .foregroundColor(Constants.Colors.text.opacity(0.6))
    }
    if let action {
      Button(action: action) { content.contentShape(Rectangle()) }
        .buttonStyle(.plain)
    } else {
      content
    }
  }
}

/// Reads the draft session for the panel.
private struct DraftPanelContent: View {
  @ObservedObject var session: DraftSession
  @ObservedObject var settings: SettingsManager

  var body: some View {
    DraftView(
      phase: session.phase,
      text: session.text,
      shortcutLabel: settings.draftShortcut.isEmpty
        ? "" : ShortcutRecorderView.displayText(for: settings.draftShortcut),
      paste: { session.toggle() },
      dismiss: { session.dismiss() }
    )
  }
}

/// Shows the draft in a floating panel that never takes focus, so the user's cursor stays in
/// the field the draft is for.
@MainActor
final class DraftPanelController {
  /// The gap between the bottom of the screen and the panel, which clears the recording pill.
  private static let bottomOffset: CGFloat = 48

  private let session: DraftSession
  private let displayManager: DisplayManager
  private var panel: OverlayPanel?
  /// The screen the draft appeared on. It stays there while it is showing.
  private var screen: NSScreen?
  private var cancellables = Set<AnyCancellable>()

  init(session: DraftSession, displayManager: DisplayManager) {
    self.session = session
    self.displayManager = displayManager
  }

  func start() {
    // Both publish before the value changes, so wait a turn and read the session itself.
    session.$phase.map { _ in () }
      .merge(with: session.$text.map { _ in () })
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.update() }
      .store(in: &cancellables)
  }

  private func update() {
    guard session.phase != .hidden else {
      panel?.orderOut(nil)
      screen = nil
      return
    }
    let panel = self.panel ?? makePanel()
    self.panel = panel
    if screen == nil { screen = displayManager.getActiveScreen() }
    guard let screen, let content = panel.contentView else { return }

    content.layoutSubtreeIfNeeded()
    let size = content.fittingSize
    let frame = NSRect(
      x: screen.frame.midX - size.width / 2,
      y: screen.frame.minY + Self.bottomOffset,
      width: size.width, height: size.height)
    panel.setFrame(frame, display: true)
    panel.orderFrontRegardless()
  }

  private func makePanel() -> OverlayPanel {
    let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: DraftView.width, height: 60)) {
      DraftPanelContent(session: self.session, settings: SettingsManager.shared)
    }
    return panel
  }
}

#Preview("Draft") {
  VStack(spacing: 24) {
    DraftView(
      phase: .ready,
      text:
        "Thursday works for me. Could we push it to 3pm though? I have a review that runs until 2:30.",
      shortcutLabel: "⌃⌥D", paste: {}, dismiss: {})
    DraftView(
      phase: .revising, text: "Thursday works for me.", shortcutLabel: "⌃⌥D", paste: {},
      dismiss: {})
    DraftView(phase: .drafting, text: "", shortcutLabel: "⌃⌥D", paste: {}, dismiss: {})
    DraftView(
      phase: .notice("Nothing to reply to"), text: "", shortcutLabel: "⌃⌥D", paste: {},
      dismiss: {})
  }
  .padding(40)
  .background(Color.gray.opacity(0.3))
}
