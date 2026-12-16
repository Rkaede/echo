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

/// The Settings page's sections, picked from the tabs along its top.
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

/// What the main window shows. Shared, so the window opens where it was left and any code can
/// send it to a page.
@MainActor
final class MainWindowModel: ObservableObject {
  static let shared = MainWindowModel()

  @Published var page: MainPage = .home
  @Published var settingsTab: SettingsTab = .general
  /// Home shows the rest of the statistics in place of its overview.
  @Published var showsStatisticsDetails = false
  /// A History row to select when History opens.
  @Published private(set) var historySelection: UUID?

  /// Shows a page from its start, so Home opens on its overview.
  func show(_ page: MainPage) {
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

/// Settings: one section at a time, picked from tabs along the top.
private struct SettingsPage: View {
  @ObservedObject private var model = MainWindowModel.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Picker("Section", selection: $model.settingsTab) {
        ForEach(SettingsTab.allCases) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .formHeaderRow(bottom: 0)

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

// MARK: - Shared pieces

/// Measures and colours the pages share, so cards and headings line up from page to page.
enum MainPageLayout {
  /// From the page's edges to its cards: the inset grouped forms give their sections, so
  /// headings and cards line up on every page.
  static let inset: CGFloat = 33
  /// Grouped forms keep their cards this wide at most, centred, and this far from the edges.
  static let formMaxWidth: CGFloat = 704
  static let formInset: CGFloat = 20
  /// The row along the top of every page: Settings' tabs, or a column's name and buttons.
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

extension View {
  /// The row along the top of a page or column. The same height everywhere, so content starts at
  /// the same place on each.
  func pageHeaderRow(
    inset: CGFloat = MainPageLayout.inset, bottom: CGFloat = MainPageLayout.headerBottom
  ) -> some View {
    frame(height: MainPageLayout.headerHeight)
      .padding(.horizontal, inset)
      .padding(.top, MainPageLayout.headerTop)
      .padding(.bottom, bottom)
  }

  /// A header row above a grouped form, whose ends line up with the form's cards at any width.
  func formHeaderRow(bottom: CGFloat = MainPageLayout.headerBottom) -> some View {
    frame(maxWidth: MainPageLayout.formMaxWidth)
      .frame(maxWidth: .infinity)
      .pageHeaderRow(inset: MainPageLayout.formInset, bottom: bottom)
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
