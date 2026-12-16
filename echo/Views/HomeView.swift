import SwiftUI

/// Home: how much the user dictates and how it is going, then their latest dictations. The rest
/// of the statistics open in place under Details.
struct HomeView: View {
  @ObservedObject private var model = MainWindowModel.shared
  @ObservedObject private var historyManager = HistoryManager.shared
  @ObservedObject private var profilesService = ProfilesService.shared
  @State private var range: StatisticsRange = .allTime
  @State private var summary: StatisticsSummary?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        if model.showsStatisticsDetails {
          RoundIconButton(systemImage: "chevron.left", label: "Back") {
            model.showsStatisticsDetails = false
          }
          Text("Statistics").font(.title3.weight(.semibold))
        }
        Spacer(minLength: 12)
        Picker("Date range", selection: $range) {
          ForEach(StatisticsRange.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
      }
      .pageHeaderRow()

      if let summary {
        if model.showsStatisticsDetails {
          ScrollView {
            content { StatisticsView(summary: summary, range: range, part: .details) }
          }
        } else {
          // The chart gives up some height before the page needs to scroll, so a window of the
          // usual size shows no scroll bar.
          ViewThatFits(in: .vertical) {
            overview(summary)
            ScrollView { overview(summary) }
          }
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, minHeight: 200)
      }
    }
    // A new dictation changes the count, which reloads the figures.
    .task(id: "\(range.rawValue)-\(historyManager.totalCount)") {
      let now = Date()
      let since = range.fetchStart(now: now)
      let rows = await historyManager.dictationStats(since: since)
      let costs = await historyManager.costs(since: since)
      summary = StatisticsSummary.make(rows: rows, costs: costs, range: range, now: now)
    }
  }

  private func overview(_ summary: StatisticsSummary) -> some View {
    content {
      StatisticsView(summary: summary, range: range, part: .overview)
      if !recent.isEmpty { recentCard }
      if !summary.isEmpty { detailsCard }
    }
  }

  private func content<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 18, content: content)
      .padding(.horizontal, MainPageLayout.inset)
      .padding(.top, MainPageLayout.contentTop)
      .padding(.bottom, 24)
  }

  private var recent: [TranscriptionHistory] {
    Array(historyManager.recentTranscriptions.prefix(3))
  }

  private var recentCard: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text("Recent").fontWeight(.medium)
        Spacer(minLength: 12)
        Button("All History") { model.show(.history) }
      }
      .frame(minHeight: 44)

      ForEach(recent) { transcription in
        Divider()
        Button {
          model.showHistory(selecting: transcription.id)
        } label: {
          HStack(spacing: 12) {
            Text(transcription.listText)
              .lineLimit(1)
              .truncationMode(.tail)
            Spacer(minLength: 12)
            Text(meta(for: transcription))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .fixedSize()
          }
          .frame(minHeight: 40)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open in History")
      }
    }
    .padding(.horizontal, 14)
    .mainCard()
  }

  /// The profile it was made with and when.
  private func meta(for transcription: TranscriptionHistory) -> String {
    let profile = transcription.profileId.flatMap { id in
      profilesService.profiles.first { $0.id == id }?.title
    }
    return [profile, transcription.relativeTimestamp].compactMap { $0 }.joined(separator: " · ")
  }

  private var detailsCard: some View {
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 2) {
        Text("More statistics").fontWeight(.medium)
        Text("Costs, dictation length, responsiveness, and each model's speed and failures")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 12)
      Button("Details") { model.showsStatisticsDetails = true }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(minHeight: 56)
    .mainCard()
  }
}

#Preview {
  HomeView()
    .frame(width: 770, height: 680)
}
