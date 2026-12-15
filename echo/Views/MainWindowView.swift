import AppKit
import SwiftUI

/// The pages of the main window, listed in its sidebar.
enum MainPage: String, CaseIterable, Identifiable {
  case home
  case profiles
  case history
  case settings

  var id: String { rawValue }

  var title: String {
    switch self {
    case .home: return "Home"
    case .profiles: return "Profiles"
    case .history: return "History"
    case .settings: return "Settings"
    }
  }

  var icon: String {
    switch self {
    case .home: return "house"
    case .profiles: return "person.crop.square"
    case .history: return "clock"
    case .settings: return "slider.horizontal.3"
    }
  }
}

/// The Settings page's sections, picked from the pills along its top.
enum SettingsTab: String, CaseIterable, Identifiable {
  case general = "General"
  case providers = "Providers"
  case shortcuts = "Shortcuts"
  case sound = "Sound"
  case assistant = "Assistant"
  case history = "History"
  case permissions = "Permissions"
  case about = "About"

  var id: String { rawValue }
}

/// A profile open in the editor, with its unsaved changes.
struct ProfileDraft: Equatable {
  var profile: Profile
  /// Not saved yet, so it cannot be duplicated, deleted or tuned.
  let isNew: Bool
  var showsAdvanced = false
}

/// What the main window shows. Shared, so the window opens where it was left and any code can
/// send it to a page.
@MainActor
final class MainWindowModel: ObservableObject {
  static let shared = MainWindowModel()

  @Published var page: MainPage = .home
  @Published var settingsTab: SettingsTab = .general
  /// The profile being edited. The Profiles page shows its list while this is nil.
  @Published var draft: ProfileDraft?
  /// Home shows the rest of the statistics in place of its overview.
  @Published var showsStatisticsDetails = false
  /// A History row to select when History opens.
  @Published private(set) var historySelection: UUID?

  /// Shows a page from its start: Home's overview, the Profiles list. An open profile's
  /// unsaved changes are dropped, as its back button would.
  func show(_ page: MainPage) {
    draft = nil
    showsStatisticsDetails = false
    historySelection = nil
    self.page = page
  }

  func showSettings(_ tab: SettingsTab) {
    show(.settings)
    settingsTab = tab
  }

  func showHistory(selecting id: UUID?) {
    show(.history)
    historySelection = id
  }
}

/// The window Open Echo shows: a sidebar of pages, and the page on the right.
struct MainWindowView: View {
  @ObservedObject private var model = MainWindowModel.shared

  var body: some View {
    HStack(spacing: 0) {
      sidebar
      page
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MainPageLayout.pageBackground)
    }
    .background(FullHeightWindowConfigurator().frame(width: 0, height: 0))
    // Drag from any empty space to move the window.
    .modifier(DragsWindow())
    .frame(
      minWidth: Constants.Windows.mainMinWidth, maxWidth: .infinity,
      minHeight: Constants.Windows.mainMinHeight, maxHeight: .infinity
    )
    .ignoresSafeArea()
  }

  // Plain buttons rather than a List, whose blank area takes clicks itself and would stop the
  // window being dragged from there.
  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach([MainPage.home, .profiles, .history]) { sidebarRow($0) }
      Spacer(minLength: 12)
      sidebarRow(.settings)
    }
    // Clears the window's close, minimise and zoom buttons.
    .padding(.top, 44)
    .padding(.horizontal, 10)
    .padding(.bottom, 12)
    .frame(width: Constants.Windows.mainSidebarWidth)
    .frame(maxHeight: .infinity)
    .background(MainPageLayout.sidebarBackground)
  }

  private func sidebarRow(_ page: MainPage) -> some View {
    MainSidebarRow(page: page, isSelected: model.page == page) {
      model.show(page)
    }
  }

  @ViewBuilder
  private var page: some View {
    switch model.page {
    case .home: HomeView()
    case .profiles: ProfilesView()
    // Two columns with their own headers, so it has no page title.
    case .history: HistoryView(initialSelection: model.historySelection)
    case .settings: SettingsPage()
    }
  }
}

private struct MainSidebarRow: View {
  let page: MainPage
  let isSelected: Bool
  let select: () -> Void
  @State private var isHovering = false

  var body: some View {
    Button(action: select) {
      HStack(spacing: 10) {
        // A fixed column keeps the titles lined up whatever the icon's width.
        Image(systemName: page.icon)
          .foregroundStyle(.secondary)
          .frame(width: 18)
        Text(page.title)
          .fontWeight(isSelected ? .semibold : .regular)
      }
      .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
      .padding(.horizontal, 10)
      .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(fillOpacity)))
      .contentShape(RoundedRectangle(cornerRadius: 7))
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }

  private var fillOpacity: Double {
    if isSelected { return 0.09 }
    return isHovering ? 0.05 : 0
  }
}

// MARK: - Settings page

/// Settings: one section at a time, picked from a row of pills.
private struct SettingsPage: View {
  @ObservedObject private var model = MainWindowModel.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader("Settings")

      FlowLayout(spacing: 4, rowSpacing: 4) {
        ForEach(SettingsTab.allCases) { tab in
          SettingsPill(title: tab.rawValue, isSelected: model.settingsTab == tab) {
            model.settingsTab = tab
          }
        }
      }
      .padding(.horizontal, MainPageLayout.inset)

      section(model.settingsTab)
        // The sections are grouped forms; their cards sit on the page itself.
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
  }

  @ViewBuilder
  private func section(_ tab: SettingsTab) -> some View {
    switch tab {
    case .general: GeneralSettingsView()
    case .providers: ProvidersSettingsView()
    case .shortcuts: ShortcutsSettingsView()
    case .sound: SoundSettingsView()
    case .assistant: AssistantSettingsView(onOpenHistorySettings: { model.settingsTab = .history })
    case .history: HistorySettingsView()
    case .permissions: PermissionsSettingsView()
    // Not a form, so it gets the page inset here; its own padding covers the first 16 points.
    case .about: AboutView().padding(.horizontal, MainPageLayout.inset - 16)
    }
  }
}

private struct SettingsPill: View {
  let title: String
  let isSelected: Bool
  let select: () -> Void
  @State private var isHovering = false

  var body: some View {
    Button(action: select) {
      Text(title)
        .fontWeight(isSelected ? .medium : .regular)
        .foregroundStyle(isSelected ? MainPageLayout.pageBackground : Color.primary.opacity(0.8))
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(
          Capsule().fill(
            isSelected ? Color.primary : Color.primary.opacity(isHovering ? 0.06 : 0))
        )
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }
}

// MARK: - Shared pieces

/// Measures and colours the pages share, so cards and headings line up from page to page.
enum MainPageLayout {
  /// From the page's edges to its cards: the inset grouped forms give their sections, so
  /// headings and cards line up on every page.
  static let inset: CGFloat = 33
  /// The row along the top of every page: its title, or History's search field and buttons.
  static let headerHeight: CGFloat = 32
  static let headerTop: CGFloat = 14
  static let headerBottom: CGFloat = 10
  /// From the header to the first card, as on a grouped form.
  static let contentTop: CGFloat = 20
  static let cardRadius: CGFloat = 12

  static let pageBackground = Color(nsColor: .windowBackgroundColor)
  static let sidebarBackground = Color(
    light: NSColor(white: 0, alpha: 0.035), dark: NSColor(white: 0, alpha: 0.18))
  /// The fill grouped forms draw their sections with on the page background.
  static let cardFill = Color(
    light: NSColor(white: 0, alpha: 0.028), dark: NSColor(white: 1, alpha: 0.04))
}

extension View {
  /// Puts the content in a card like a grouped form's section.
  func mainCard() -> some View {
    background(
      RoundedRectangle(cornerRadius: MainPageLayout.cardRadius, style: .continuous)
        .fill(MainPageLayout.cardFill)
    )
  }
}

/// The top of a page: an optional back button, its title, then the page's own controls on the
/// right. Every page's header is the same height, so content starts at the same place on each.
struct PageHeader<Accessory: View>: View {
  let title: String
  var onBack: (() -> Void)?
  let accessory: Accessory

  init(_ title: String, onBack: (() -> Void)? = nil, @ViewBuilder accessory: () -> Accessory) {
    self.title = title
    self.onBack = onBack
    self.accessory = accessory()
  }

  var body: some View {
    HStack(spacing: 10) {
      if let onBack {
        RoundIconButton(systemImage: "chevron.left", label: "Back", action: onBack)
      }
      Text(title)
        .font(.title3.weight(.semibold))
        .lineLimit(1)
      Spacer(minLength: 12)
      accessory
    }
    .frame(height: MainPageLayout.headerHeight)
    .padding(.horizontal, MainPageLayout.inset)
    .padding(.top, MainPageLayout.headerTop)
    .padding(.bottom, MainPageLayout.headerBottom)
  }
}

extension PageHeader where Accessory == EmptyView {
  init(_ title: String, onBack: (() -> Void)? = nil) {
    self.init(title, onBack: onBack) { EmptyView() }
  }
}

/// A round button holding one symbol, for back and new.
struct RoundIconButton: View {
  let systemImage: String
  let label: String
  let action: () -> Void
  @State private var isHovering = false

  var body: some View {
    Button(action: action) {
      RoundIcon(systemImage: systemImage, isHovering: isHovering)
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .accessibilityLabel(label)
    .help(label)
  }
}

/// The face of a round icon button, also used as a menu's label.
struct RoundIcon: View {
  let systemImage: String
  var isHovering = false

  var body: some View {
    Image(systemName: systemImage)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(.secondary)
      .frame(width: 30, height: 30)
      .background(Circle().fill(Color.primary.opacity(isHovering ? 0.1 : 0.06)))
      .contentShape(Circle())
  }
}

/// Lays its views out in rows, starting a new row when the next view would not fit.
struct FlowLayout: Layout {
  var spacing: CGFloat
  var rowSpacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(for: subviews, width: proposal.width ?? .infinity)
    let width = frames.map(\.maxX).max() ?? 0
    let height = frames.map(\.maxY).max() ?? 0
    return CGSize(width: proposal.width ?? width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (subview, frame) in zip(subviews, frames(for: subviews, width: bounds.width)) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }

  private func frames(for subviews: Subviews, width: CGFloat) -> [CGRect] {
    var frames: [CGRect] = []
    var origin = CGPoint.zero
    var rowHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if origin.x > 0 && origin.x + size.width > width {
        origin = CGPoint(x: 0, y: origin.y + rowHeight + rowSpacing)
        rowHeight = 0
      }
      frames.append(CGRect(origin: origin, size: size))
      origin.x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return frames
  }
}

extension Color {
  /// A colour with one value in light mode and another in dark mode.
  init(light: NSColor, dark: NSColor) {
    self.init(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      })
  }
}

#Preview {
  MainWindowView()
    .frame(width: Constants.Windows.mainWidth, height: Constants.Windows.mainHeight)
    .environmentObject(UpdateManager(startImmediately: false))
}
