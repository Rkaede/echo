import AppKit
import SwiftUI

/// The tasks the user has handed to agents: what is running, and what came back.
struct AgentsView: View {
  @ObservedObject private var store = AgentStore.shared
  @ObservedObject private var settings = SettingsManager.shared
  @ObservedObject var selection: AgentSelection

  var body: some View {
    Group {
      if store.tasks.isEmpty {
        emptyState
      } else {
        list
      }
    }
    .frame(minWidth: 460, minHeight: 360)
    .background(Color(NSColor.windowBackgroundColor))
    .task { await store.load() }
  }

  private var emptyState: some View {
    VStack(spacing: 10) {
      Image(systemName: "sparkles")
        .font(.system(size: 30))
        .foregroundStyle(.tertiary)
      Text(
        settings.agentsEnabled
          ? "Start a dictation with “\(settings.agentKeyword)” to hand Echo a task."
          : "Turn agents on in Settings › Assistant."
      )
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(store.tasks) { task in
            AgentTaskRow(
              task: task,
              isExpanded: selection.expanded == task.id,
              toggle: {
                selection.expanded = selection.expanded == task.id ? nil : task.id
              }
            )
            .id(task.id)
          }

          if store.tasks.contains(where: { $0.status != .running }) {
            HStack {
              Spacer()
              Button("Clear Finished") {
                selection.expanded = nil
                store.clearFinished()
              }
              .buttonStyle(.link)
              .font(.callout)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
          }
        }
        .padding(.vertical, 6)
      }
      .onChange(of: selection.expanded) { _, id in
        guard let id else { return }
        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .top) }
      }
    }
  }
}

/// Which task is open. Held outside the view so a notification can open one.
@MainActor
final class AgentSelection: ObservableObject {
  @Published var expanded: UUID?
}

private struct AgentTaskRow: View {
  let task: AgentTask
  let isExpanded: Bool
  let toggle: () -> Void

  @State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      if isExpanded {
        detail
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(
      RoundedRectangle(cornerRadius: 8)
        .fill(isHovered || isExpanded ? Color.primary.opacity(0.04) : Color.clear)
        .padding(.horizontal, 8)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(perform: toggle)
    .contextMenu {
      if let result = task.result, task.status == .done {
        Button("Copy Result") { copy(result) }
      }
      Button("Copy Task") { copy(task.request) }
      if task.status == .running {
        Button("Stop") { AgentService.shared.cancel(task.id) }
      } else {
        Button("Delete", role: .destructive) { AgentStore.shared.delete(task.id) }
      }
    }
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      statusIcon
        .frame(width: 16, height: 16)
        // Sits on the first line's centre rather than its baseline.
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }

      VStack(alignment: .leading, spacing: 3) {
        Text(task.request)
          .font(.system(size: 13, weight: .medium))
          .lineLimit(isExpanded ? nil : 2)
          .fixedSize(horizontal: false, vertical: true)

        if !isExpanded, let subtitle {
          Text(subtitle)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      // The same width whichever is showing, so the text beside it does not reflow.
      ZStack(alignment: .trailing) {
        Text(task.createdAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
          .font(.caption)
          .foregroundStyle(.tertiary)
          .opacity(isHovered ? 0 : 1)
        actions.opacity(isHovered ? 1 : 0)
      }
      .frame(width: 64, alignment: .trailing)
    }
  }

  @ViewBuilder
  private var statusIcon: some View {
    switch task.status {
    case .running:
      ProgressView().controlSize(.small)
    case .done:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
    case .failed:
      Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
    case .cancelled:
      Image(systemName: "minus.circle").foregroundStyle(.secondary)
    }
  }

  private var subtitle: String? {
    switch task.status {
    case .running: return task.steps.last?.detail ?? "Working"
    case .done: return task.headline
    case .failed: return task.result
    case .cancelled: return "Stopped"
    }
  }

  private var actions: some View {
    HStack(spacing: 10) {
      if task.status == .done, let result = task.result {
        iconButton("doc.on.doc", help: "Copy result") { copy(result) }
      }
      if task.status == .running {
        iconButton("stop.circle", help: "Stop") { AgentService.shared.cancel(task.id) }
      } else {
        iconButton("trash", help: "Delete") { AgentStore.shared.delete(task.id) }
      }
    }
  }

  private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(help)
  }

  private var detail: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let result = task.result {
        Text(Self.rendered(result))
          .font(.system(size: 13))
          .lineSpacing(3)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      if !task.steps.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(Array(task.steps.enumerated()), id: \.offset) { _, step in
            Text(step.detail)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }
    }
    // Lines up with the request text, past the status icon.
    .padding(.leading, 26)
    .padding(.top, 10)
  }

  /// The result with its inline Markdown (bold, links, code) rendered and line breaks kept.
  private static func rendered(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}

/// Owns the Agents window. It lives in AppKit so the menu bar and a clicked notification can
/// both open it, without a SwiftUI scene in between.
@MainActor
final class AgentsWindowController {
  static let shared = AgentsWindowController()

  private var window: NSWindow?
  private let selection = AgentSelection()

  /// Shows the window, with one task opened when given.
  func show(selecting taskID: UUID? = nil) {
    if let taskID { selection.expanded = taskID }
    let window = self.window ?? makeWindow()
    self.window = window
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.title = "Agents"
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: AgentsView(selection: selection))
    if !window.setFrameUsingName("EchoAgentsWindow") { window.center() }
    window.setFrameAutosaveName("EchoAgentsWindow")
    return window
  }
}

#Preview("Agents") {
  AgentsView(selection: AgentSelection())
    .frame(width: 560, height: 520)
}
