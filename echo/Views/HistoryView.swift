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

  private let itemsPerPage = 50
  
  private var truncatedSearchText: String {
    if searchText.count <= 30 {
      return searchText
    }
    return String(searchText.prefix(30)) + "..."
  }

  var body: some View {
    VStack(spacing: 0) {

      HSplitView {
        // Left sidebar
        VStack(spacing: 12) {
          // Search input with spacing
          VStack(spacing: 0) {
            Spacer()
              .frame(height: 12)
            
            HStack {
              Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
              
              TextField("Search...", text: $searchText)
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
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)
            .padding(.horizontal)
          }
          
          if historyManager.allTranscriptions.isEmpty {
            emptyStateView
          } else if let error = historyManager.searchError, !searchText.isEmpty {
            searchErrorView(error: error)
          } else if !searchText.isEmpty && searchResults.isEmpty && !isSearching {
            noSearchResultsView
          } else {
            historyListWithoutSearch
          }
        }
        .frame(minWidth: 300, idealWidth: 340, maxWidth: 500)

        // Right detail view
        VStack {
          if let selected = selectedTranscription {
            detailView(for: selected)
          } else {
            emptyDetailView
          }
        }
        .frame(minWidth: 360)
        .background(Color(nsColor: .textBackgroundColor))
      }
    }
    .onAppear {
      // Ensure we present the latest data when the window opens
      historyManager.refresh()
      if let initialSelection {
        selectedTranscription =
          (historyManager.recentTranscriptions + historyManager.allTranscriptions)
          .first { $0.id == initialSelection }
      }
    }
    .alert("Delete All Transcriptions", isPresented: $showingDeleteAllAlert) {
      Button("Cancel", role: .cancel) {}
      Button("Delete All", role: .destructive) {
        deleteAllTranscriptions()
      }
    } message: {
      Text("This will permanently delete all transcription history. This action cannot be undone.")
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

  private var emptyDetailView: some View {
    VStack(spacing: 16) {
      Image(systemName: "doc.text")
        .font(.system(size: 48))
        .foregroundColor(.secondary)

      Text("Select a transcription to view details")
        .font(.title2)
        .foregroundColor(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var historyListWithoutSearch: some View {
    // Built once per render; rows read their position from the index instead of
    // re-deriving the list for every row
    let transcriptions = visibleTranscriptions
    let page = Array(transcriptions.prefix((currentPage + 1) * itemsPerPage))

    return ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(Array(page.enumerated()), id: \.element.id) { index, transcription in
          HistoryRowView(
            transcription: transcription,
            isSelected: selectedTranscription?.id == transcription.id,
            isFirstItem: index == 0
          )
          .onTapGesture {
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
      // .padding(.horizontal, 8)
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
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          HStack {
            Text(transcription.formattedTimestamp)
              .font(.title2)
              .fontWeight(.semibold)
            
            Spacer()
            
            HStack(spacing: 8) {
              Button(action: {
                copyToClipboard(shownText(for: transcription))
              }) {
                HStack(spacing: 4) {
                  Image(systemName: "doc.on.doc")
                  Text("Copy")
                    .padding(.vertical, 4)
                }
              }
              .buttonStyle(.bordered)
              
              Button(role: .destructive, action: {
                deleteTranscription(transcription)
                selectedTranscription = nil
              }) {
                HStack(spacing: 4) {
                  Image(systemName: "trash")
                  Text("Delete")
                    .padding(.vertical, 4)
                  
                }
              }
              .buttonStyle(.bordered)
            }
          }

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
        .padding()
      }
      
      // Fixed audio controls at bottom
      AudioControlsView(transcription: transcription)
    }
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
    }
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
      if versions.contains(.pasted) { parts.append("Cleaned is the text Echo pasted.") }
      parts.append("Raw is the transcript before clean-up.")
    } else {
      parts.append("Written is the text Echo pasted.")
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

  private func deleteTranscription(_ transcription: TranscriptionHistory) {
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
  let transcription: TranscriptionHistory
  let isSelected: Bool
  let isFirstItem: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(transcription.displayText)
        .lineLimit(3)
        .multilineTextAlignment(.leading)

      HStack {
        Text(transcription.relativeTimestamp)
          .font(.caption)
          .foregroundColor(.secondary)
        Spacer()

        Text("\(transcription.wordCount) words")
          .font(.caption)
          .foregroundColor(.secondary)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 0)
        .fill(
          isSelected
            ? Color.accentColor.opacity(0.15) : Color(NSColor.controlBackgroundColor).opacity(0.3)
        )
    )
    .overlay(
      VStack(spacing: 0) {
        // Top border for first item
        if isFirstItem {
          Rectangle()
            .frame(height: 1)
            .foregroundColor(Color.gray.opacity(0.2))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        
        Spacer()
        
        // Bottom border for all items
        Rectangle()
          .frame(height: 1)
          .foregroundColor(Color.gray.opacity(0.2))
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
      }
    )
    // .padding(.vertical, 2)
  }
}

#Preview {
  HistoryView()
    .frame(width: 800, height: 600)
}
