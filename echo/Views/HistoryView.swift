import SwiftUI

struct HistoryView: View {
  /// A row to select when the view opens, such as one picked on Home.
  var initialSelection: UUID?

  @ObservedObject private var historyManager = HistoryManager.shared
  @State private var searchText = ""
  @State private var selectedTranscription: TranscriptionHistory?
  @State private var showingDeleteAllAlert = false
  @State private var currentPage = 0
  @State private var isLoadingMore = false
  @State private var searchResults: [TranscriptionHistory] = []
  @State private var isSearching = false
  @State private var textVersion: TextVersion = .pasted
  @State private var costs: [APICost] = []

  /// Which text the detail pane shows for a row that has more than one. The choice stays as
  /// you move between rows, so several can be compared the same way.
  private enum TextVersion: CaseIterable, Identifiable {
    /// What the user ended up with after changing the pasted text.
    case edited
    /// What Echo pasted: the cleaned transcript, or the text it wrote.
    case pasted
    /// What was said.
    case spoken

    var id: Self { self }

    func label(for kind: HistoryKind) -> String {
      switch self {
      case .edited: return "Edited"
      case .pasted: return kind == .dictation ? "Cleaned" : "Written"
      case .spoken: return kind == .dictation ? "Raw" : "Said"
      }
    }

    func copyTitle(for kind: HistoryKind) -> String {
      switch self {
      case .edited: return "Copy Edited Text"
      case .pasted: return kind == .dictation ? "Copy Cleaned Text" : "Copy Written Text"
      case .spoken: return kind == .dictation ? "Copy Raw Transcript" : "Copy What Was Said"
      }
    }

    func text(in transcription: TranscriptionHistory) -> String? {
      switch self {
      case .edited: return transcription.finalText
      case .pasted: return transcription.postProcessedText
      case .spoken:
        return transcription.transcribedText.isEmpty ? nil : transcription.transcribedText
      }
    }

    /// The versions a row has, in the order the picker shows them.
    static func available(in transcription: TranscriptionHistory) -> [TextVersion] {
      allCases.filter { $0.text(in: transcription) != nil }
    }
  }

  @State private var listColumnWidth: CGFloat = 0
  @State private var listContentWidth: CGFloat = 0

  private let itemsPerPage = 50

  /// From the list column's edges to the search field and the rows.
  private static let listInset: CGFloat = 10
  /// Matches the audio controls under the text.
  private static let detailInset: CGFloat = 16

  /// The width an always-visible scroll bar takes from the list, or 0 when scroll bars float
  /// over it. The bar then fills the right margin, so the rows still end where search does.
  /// Measured, because the system can report its scroll bar style late.
  private var scrollBarWidth: CGFloat {
    listContentWidth > 0 ? max(0, listColumnWidth - listContentWidth) : 0
  }
  
  private var truncatedSearchText: String {
    if searchText.count <= 30 {
      return searchText
    }
    return String(searchText.prefix(30)) + "..."
  }

  var body: some View {
    Group {
      if historyManager.allTranscriptions.isEmpty {
        emptyStateView
      } else {
        HSplitView {
          // Split view panes are inset for the window's hidden title bar again, so each has to
          // ignore it for the columns to reach the top.
          listColumn
            .ignoresSafeArea()
            .frame(minWidth: 300, idealWidth: 340, maxWidth: 500, maxHeight: .infinity)
            .background(MainPageLayout.pageBackground)

          detailColumn
            .ignoresSafeArea()
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            .background(MainPageLayout.pageBackground)
        }
      }
    }
    .onAppear {
      // Ensure we present the latest data when the window opens
      historyManager.refresh()
      selectIfNeeded()
    }
    .task {
      // The row may be older than the ones listed.
      if let initialSelection,
        let row = await historyManager.transcription(id: initialSelection)
      {
        selectedTranscription = row
      }
    }
    .onChange(of: historyManager.allTranscriptions.first?.id) { selectIfNeeded() }
    .alert("Delete All Transcriptions", isPresented: $showingDeleteAllAlert) {
      Button("Cancel", role: .cancel) {}
      Button("Delete All", role: .destructive) {
        deleteAllTranscriptions()
      }
    } message: {
      Text("This will permanently delete all transcription history. This action cannot be undone.")
    }
  }


  private var listColumn: some View {
    VStack(spacing: 0) {
      searchField
        .padding(.leading, Self.listInset)
        .padding(.trailing, scrollBarWidth > 0 ? scrollBarWidth : Self.listInset)
        .padding(.top, MainPageLayout.headerTop)
        .padding(.bottom, MainPageLayout.headerBottom)

      if let error = historyManager.searchError, !searchText.isEmpty {
        searchErrorView(error: error)
      } else if !searchText.isEmpty && searchResults.isEmpty && !isSearching {
        noSearchResultsView
      } else {
        historyListWithoutSearch
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listColumnWidth = $0 }
  }

  private var searchField: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundColor(.secondary)

      TextField("Search", text: $searchText)
        .textFieldStyle(.plain)
        .onKeyPress(.escape) {
          searchText = ""
          return .handled
        }
        .onChange(of: searchText) {
          currentPage = 0
          performSearch()
        }
    }
    .padding(.horizontal, HistoryRowView.inset)
    .frame(height: MainPageLayout.headerHeight)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
  }

  @ViewBuilder
  private var detailColumn: some View {
    if let selected = selectedTranscription {
      detailView(for: selected)
    } else {
      Color.clear
    }
  }

  private var emptyStateView: some View {
    VStack(spacing: 16) {
      Image(systemName: "text.bubble")
        .font(.system(size: 48))
        .foregroundColor(.secondary)

      Text("No Transcriptions Yet")
        .font(.title2)
        .fontWeight(.semibold)

      Text("Your transcription history will appear here after you start recording.")
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var noSearchResultsView: some View {
    VStack(spacing: 16) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 48))
        .foregroundColor(.secondary)

      Text("No Results Found")
        .font(.title2)
        .fontWeight(.semibold)

      Text("No transcriptions match your search for \"\(truncatedSearchText)\"")
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
      
      Button("Clear Search") {
        searchText = ""
      }
      .buttonStyle(.bordered)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func searchErrorView(error: String) -> some View {
    VStack(spacing: 16) {
      Image(systemName: "exclamationmark.triangle")
        .font(.system(size: 48))
        .foregroundColor(.orange)

      Text("Search Error")
        .font(.title2)
        .fontWeight(.semibold)

      Text("FTS5 search is not available. Please check your SQLite installation.")
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
      
      Button("Clear Search") {
        searchText = ""
      }
      .buttonStyle(.bordered)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var historyListWithoutSearch: some View {
    // Built once per render, for the rows and the paging below them.
    let transcriptions = visibleTranscriptions
    let page = Array(transcriptions.prefix((currentPage + 1) * itemsPerPage))

    return ScrollView {
      LazyVStack(spacing: 2) {
        ForEach(page) { transcription in
          HistoryRowView(
            transcription: transcription,
            isSelected: selectedTranscription?.id == transcription.id
          ) {
            selectedTranscription = transcription
          }
          .contextMenu {
            let versions = TextVersion.available(in: transcription)
            ForEach(versions) { version in
              Button(versions.count == 1 ? "Copy Text" : version.copyTitle(for: transcription.kind)) {
                copyToClipboard(version.text(in: transcription) ?? "")
              }
            }

            Button("Delete", role: .destructive) {
              deleteTranscription(transcription)
            }
          }
        }

        if transcriptions.count > page.count {
          loadingTriggerView
        } else if !transcriptions.isEmpty {
          noMoreItemsView
        }
      }
      .padding(.leading, Self.listInset)
      .padding(.trailing, scrollBarWidth > 0 ? 0 : Self.listInset)
      .padding(.bottom, Self.listInset)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listContentWidth = $0 }
    }
  }

  private var loadingTriggerView: some View {
    VStack {
      if isLoadingMore {
        HStack {
          ProgressView()
            .scaleEffect(0.8)
          Text("Loading more...")
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding()
      } else {
        Color.clear
          .frame(height: 1)
      }
    }
    .onAppear {
      loadMoreItems()
    }
  }
  
  private var noMoreItemsView: some View {
    Text("No more transcriptions")
      .font(.caption)
      .foregroundColor(.secondary)
      .padding()
  }

  private var visibleTranscriptions: [TranscriptionHistory] {
    if !searchText.isEmpty {
      return searchResults
    } else {
      // Already newest first: HistoryRepository queries ORDER BY timestamp DESC
      return historyManager.allTranscriptions
    }
  }

  private var hasMorePages: Bool {
    visibleTranscriptions.count > (currentPage + 1) * itemsPerPage
  }

  private func detailView(for transcription: TranscriptionHistory) -> some View {
    VStack(spacing: 0) {
      detailHeader(for: transcription)

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          VStack(alignment: .leading, spacing: 8) {
            metadataGrid(for: transcription)
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          Divider()
            .padding(.vertical, 8)

          VStack(alignment: .leading, spacing: 12) {
            // Only rows Echo changed, or the user edited afterwards, have texts to choose between.
            let versions = TextVersion.available(in: transcription)
            if versions.count > 1 {
              Picker(
                "Text",
                selection: Binding(
                  get: { shownVersion(for: transcription) },
                  set: { textVersion = $0 }
                )
              ) {
                ForEach(versions) { version in
                  Text(version.label(for: transcription.kind)).tag(version)
                }
              }
              .pickerStyle(.segmented)
              .labelsHidden()
              .fixedSize()
              .help(versionsHelp(for: transcription, versions: versions))
            }

            Text(shownText(for: transcription))
              .textSelection(.enabled)
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          // Add extra space at bottom to prevent content from being hidden behind audio controls
          Spacer()
            .frame(height: 60)
        }
        .padding(.horizontal, Self.detailInset)
        .padding(.top, 8)
      }

      // Fixed audio controls at bottom
      AudioControlsView(transcription: transcription)
    }
  }

  /// Level with the search field, so both columns start on the same line.
  private func detailHeader(for transcription: TranscriptionHistory) -> some View {
    HStack(spacing: 8) {
      Text(transcription.formattedTimestamp)
        .font(.title3.weight(.semibold))
        .lineLimit(1)

      Spacer(minLength: 12)

      RoundIconButton(systemImage: "doc.on.doc", label: "Copy") {
        copyToClipboard(shownText(for: transcription))
      }
      RoundIconButton(systemImage: "trash", label: "Delete") {
        deleteTranscription(transcription)
      }
    }
    .pageHeaderRow(inset: Self.detailInset)
  }

  private func metadataGrid(for transcription: TranscriptionHistory) -> some View {
    Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
      // A draft was written before anything was said, so it has no recording.
      if transcription.kind != .draft {
        GridRow {
          Text("Duration:")
            .foregroundColor(.secondary)
          Text(transcription.formattedDuration)
        }
      }

      GridRow {
        Text("Word Count:")
          .foregroundColor(.secondary)
        Text("\(transcription.wordCount)")
      }

      if !transcription.modelUsed.isEmpty {
        GridRow {
          Text("Model:")
            .foregroundColor(.secondary)
          Text(transcription.modelUsed)
        }
      }

      if let model = transcription.postProcessingModel {
        GridRow {
          Text(transcription.kind == .dictation ? "Clean-up Model:" : "Writing Model:")
            .foregroundColor(.secondary)
          Text(cleanUpModelLabel(model))
        }
      }

      if let profileId = transcription.profileId,
        let profile = ProfilesService.shared.profiles.first(where: { $0.id == profileId })
      {
        GridRow {
          Text("Profile:")
            .foregroundColor(.secondary)
          Text(profile.title)
        }
      }

      if let app = transcription.applicationContext {
        GridRow {
          Text("Application:")
            .foregroundColor(.secondary)
          Text(app)
        }
      }

      if let language = transcription.languageDetected {
        GridRow {
          Text("Language:")
            .foregroundColor(.secondary)
          Text(language)
        }
      }

      if transcription.kind != .draft {
        GridRow {
          Text("Processing Time:")
            .foregroundColor(.secondary)
          Text(String(format: "%.2fs", transcription.totalTranscriptionTime))
        }
      }

      if !costs.isEmpty {
        GridRow {
          Text("Cost:")
            .foregroundColor(.secondary)
          Text(costLabel)
        }
      }
    }
    // Clean-up is paid for after the row appears, so its cost arrives with its text.
    .task(id: "\(transcription.id)-\(transcription.postProcessingModel ?? "")") {
      costs = await CostRepository.shared.costs(historyID: transcription.id)
    }
  }

  private var costLabel: String {
    let total = StatisticsFormat.cost(costs.reduce(0) { $0 + $1.cost })
    return costs.contains { $0.source == .estimated } ? "\(total) (estimate)" : total
  }

  /// The chosen version when the row has it, otherwise the nearest one it does have.
  private func shownVersion(for transcription: TranscriptionHistory) -> TextVersion {
    let versions = TextVersion.available(in: transcription)
    if versions.contains(textVersion) { return textVersion }
    return [.pasted, .spoken, .edited].first(where: versions.contains) ?? .spoken
  }

  /// The text the detail pane shows and its Copy button copies.
  private func shownText(for transcription: TranscriptionHistory) -> String {
    shownVersion(for: transcription).text(in: transcription) ?? transcription.transcribedText
  }

  private func versionsHelp(
    for transcription: TranscriptionHistory, versions: [TextVersion]
  ) -> String {
    var parts: [String] = []
    if versions.contains(.edited) { parts.append("Edited is the text after your changes.") }
    if transcription.kind == .dictation {
      if versions.contains(.pasted) { parts.append("Cleaned is the text Echo inserted.") }
      parts.append("Raw is the transcript before clean-up.")
    } else {
      parts.append("Written is the text Echo inserted.")
      if versions.contains(.spoken) { parts.append("Said is what you told it.") }
    }
    return parts.joined(separator: " ")
  }

  /// The stored clean-up or writing model as Settings names it, or the stored ID for a model
  /// that is no longer offered.
  private func cleanUpModelLabel(_ model: String) -> String {
    if let option = PostProcessingModelOption.allOptions.first(where: { $0.value == model }) {
      return "\(option.label) · \(option.provider.displayName)"
    }
    if let option = AssistantModelOption.allOptions.first(where: { $0.value == model }) {
      return "\(option.label) · \(option.provider.displayName)"
    }
    return model
  }

  /// Opens on the row picked on Home, or the newest one.
  private func selectIfNeeded() {
    guard selectedTranscription == nil else { return }
    let all = historyManager.allTranscriptions
    selectedTranscription = all.first { $0.id == initialSelection } ?? all.first
  }

  private func deleteTranscription(_ transcription: TranscriptionHistory) {
    if selectedTranscription?.id == transcription.id {
      // Move to the next row down, or the one above when the last row goes.
      let rows = visibleTranscriptions
      let index = rows.firstIndex { $0.id == transcription.id }
      let neighbour = index.flatMap { index in
        rows.indices.contains(index + 1) ? rows[index + 1] : rows[..<index].last
      }
      selectedTranscription =
        neighbour ?? historyManager.allTranscriptions.first { $0.id != transcription.id }
    }
    searchResults.removeAll { $0.id == transcription.id }
    historyManager.deleteTranscription(id: transcription.id)
  }

  private func deleteAllTranscriptions() {
    historyManager.deleteAllTranscriptions()
    selectedTranscription = nil
    currentPage = 0
  }

  private func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  
  private func loadMoreItems() {
    guard !isLoadingMore && hasMorePages else { return }
    
    isLoadingMore = true
    
    // Add a small delay to prevent rapid successive loads
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
      currentPage += 1
      isLoadingMore = false
    }
  }
  
  private func performSearch() {
    guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      searchResults = []
      isSearching = false
      return
    }
    
    isSearching = true
    
    Task {
      let results = await historyManager.searchWithSnippets(query: searchText)
      
      await MainActor.run {
        self.searchResults = results.map { (transcription, snippet) in
          transcription.withSearchSnippet(snippet)
        }
        self.isSearching = false
      }
    }
  }
}

struct HistoryRowView: View {
  /// From the row's edge to its text. The search field uses it too, so both line up.
  static let inset: CGFloat = 12

  let transcription: TranscriptionHistory
  let isSelected: Bool
  let select: () -> Void
  @State private var isHovering = false

  var body: some View {
    Button(action: select) {
      VStack(alignment: .leading, spacing: 6) {
        Text(transcription.displayText)
          .lineLimit(3)
          .multilineTextAlignment(.leading)

        HStack {
          Text(transcription.relativeTimestamp)
          Spacer()
          Text("\(transcription.wordCount) words")
        }
        .font(.caption)
        .foregroundColor(.secondary)
      }
      .padding(.horizontal, Self.inset)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(fillOpacity)))
      .contentShape(RoundedRectangle(cornerRadius: 8))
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

#Preview {
  HistoryView()
    .frame(width: 800, height: 600)
}
