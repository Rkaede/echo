import Charts
import SwiftUI

/// Home's figures: how much the user dictates, and how fast and how reliable each
/// transcription and clean-up model has been for them. All of it comes from the history
/// database through `StatisticsSummary`. The overview is Home's tiles and activity chart; the
/// details are everything else, on Home's Statistics page.
struct StatisticsView: View {
  enum Part {
    case overview
    case details
  }

  private enum LengthUnit: String, CaseIterable, Identifiable {
    case words = "Words"
    case seconds = "Seconds"
    var id: String { rawValue }
  }

  let summary: StatisticsSummary
  let range: StatisticsRange
  let part: Part
  @ObservedObject private var settings = SettingsManager.shared
  @State private var lengthUnit: LengthUnit = .words
  @State private var hoveredCostDate: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      if summary.isEmpty {
        emptyState
      } else {
        switch part {
        case .overview:
          tiles(summary)
          activitySection(summary)
        case .details:
          if summary.costs.requests > 0 { costSections(summary.costs) }
          lengthSection(summary)
          if !summary.responsiveness.isEmpty {
            responsivenessSection(summary.responsiveness)
          }
          speedSection(
            "Transcription speed", detail: "From the end of the recording to the transcript.",
            whenEmpty: "No dictations were transcribed in this range.",
            speeds: summary.transcriptionSpeed, name: StatisticsModelName.transcription)
          troubleSection(
            "Transcription trouble", detail: "A failure inserts no text.",
            troubles: summary.transcriptionTrouble, name: StatisticsModelName.transcription,
            fallsBack: true)
          speedSection(
            "Clean-up speed", detail: "From the transcript to the cleaned text.",
            whenEmpty: "No dictations were cleaned up in this range.",
            speeds: summary.cleanupSpeed, name: StatisticsModelName.cleanup)
          // With no clean-up in the range, the speed section already says so.
          if !summary.cleanupSpeed.isEmpty || !summary.cleanupTrouble.isEmpty {
            troubleSection(
              "Clean-up trouble", detail: "A failure inserts the raw transcript.",
              troubles: summary.cleanupTrouble, name: StatisticsModelName.cleanup,
              fallsBack: false)
          }
        }
      }
    }
  }

  private var emptyState: some View {
    ContentUnavailableView(
      range == .allTime ? "No dictations yet" : "No dictations in the last \(range.label)",
      systemImage: "chart.bar",
      description: Text(
        settings.enableHistory
          ? "Statistics are worked out from your history as you dictate."
          : "History is off, so dictations aren't counted. Turn it on in Settings › History.")
    )
    .frame(maxWidth: .infinity, minHeight: 300)
  }

  // MARK: - Totals

  /// One card per figure. A figure with nothing to go on, such as stop to text before Echo
  /// measured it, is left out rather than shown as a dash.
  private func tiles(_ summary: StatisticsSummary) -> some View {
    let change: String = {
      if let change = summary.dictationChange, let days = range.days {
        let sign = change >= 0 ? "+" : "−"
        return "\(sign)\(Int((abs(change) * 100).rounded()))% on the \(days) days before"
      }
      if range == .allTime, let first = summary.firstDictation {
        return "since \(first.formatted(.dateTime.day().month(.wide)))"
      }
      return "in the last \(range.label)"
    }()
    return HStack(alignment: .top, spacing: 12) {
      tile("Dictations", summary.dictations.formatted(), change)
      tile(
        "Words", StatisticsFormat.compact(summary.words),
        "\(summary.wordsPerDictation) per dictation")
      if let stopToPaste = summary.responsiveness.stopToPaste?.median {
        tile("Stop to text", StatisticsFormat.seconds(stopToPaste), "typical")
      }
      if summary.costs.requests > 0 {
        tile(
          "Cost", StatisticsFormat.cost(summary.costs.total),
          summary.costs.perThousandDictations.map {
            "\(StatisticsFormat.cost($0)) per 1,000 dictations"
          } ?? "in US dollars")
      }
    }
    // Every card as tall as the tallest.
    .fixedSize(horizontal: false, vertical: true)
  }

  private func tile(_ label: String, _ value: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.system(size: 22, weight: .semibold))
      Text(detail).font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .mainCard()
    .accessibilityElement(children: .combine)
  }

  // MARK: - Activity and length

  private func activitySection(_ summary: StatisticsSummary) -> some View {
    let unit: Calendar.Component = summary.activityIsWeekly ? .weekOfYear : .day
    let busiest = summary.activity.max { $0.count < $1.count }
    return StatisticsSection(summary.activityIsWeekly ? "Dictations per week" : "Dictations per day") {
      EmptyView()
    } content: {
      Chart(summary.activity) { bucket in
        BarMark(
          x: .value("Date", bucket.start, unit: unit),
          y: .value("Dictations", bucket.count),
          width: .ratio(0.8)
        )
        .cornerRadius(3)
      }
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 5)) { _ in
          AxisValueLabel(format: .dateTime.day().month(.abbreviated))
        }
      }
      .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
      // Shrinks so Home can fit its window without scrolling.
      .frame(minHeight: 110, idealHeight: 110, maxHeight: 150)
      if let busiest, busiest.count > 0 {
        let day = busiest.start.formatted(.dateTime.day().month(.abbreviated))
        Text(
          "Busiest: \(summary.activityIsWeekly ? "week of " : "")\(day), \(busiest.count.formatted()) dictations."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private func lengthSection(_ summary: StatisticsSummary) -> some View {
    let words = lengthUnit == .words
    let buckets = words ? summary.lengthByWords : summary.lengthBySeconds
    let unit = lengthUnit.rawValue.lowercased()
    let common = buckets.max { $0.count < $1.count }
    return StatisticsSection("Dictation length") {
      Picker("Length in", selection: $lengthUnit) {
        ForEach(LengthUnit.allCases) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      .controlSize(.small)
    } content: {
      Chart(buckets) { bucket in
        BarMark(
          x: .value("Length", bucket.label),
          y: .value("Share", bucket.share * 100),
          width: .fixed(24)
        )
        .cornerRadius(3)
        .annotation(position: .top, spacing: 3) {
          Text(StatisticsFormat.share(bucket.share)).font(.caption2)
        }
        .accessibilityLabel("\(bucket.label) \(unit)")
        .accessibilityValue("\(StatisticsFormat.share(bucket.share)) of dictations")
      }
      // Room above the tallest column for its label.
      .chartYScale(domain: 0...StatisticsFormat.niceCeiling((common?.share ?? 0) * 110))
      .chartXAxis {
        AxisMarks { value in
          AxisValueLabel {
            Text(value.as(String.self) ?? "").font(.system(size: 9.5)).fixedSize()
          }
        }
      }
      .chartYAxis {
        AxisMarks(values: .automatic(desiredCount: 3)) { value in
          AxisGridLine()
          AxisValueLabel { Text("\(value.as(Double.self).map { Int($0) } ?? 0)%") }
        }
      }
      .frame(height: 150)
      if let common, common.count > 0 {
        let longest = words ? summary.longestWords : summary.longestSeconds
        Text("Most common: \(common.label.lowercased()) \(unit). Longest: \(longest.formatted()) \(unit).")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  // MARK: - Costs

  @ViewBuilder
  private func costSections(_ costs: CostSummary) -> some View {
    costsOverTime(costs)
    costTable(
      "Cost by use", column: "Use", lines: costs.byPurpose, color: { $0.group.color },
      name: { StatisticsModelName(label: $0.label, provider: nil) },
      detail:
        "In US dollars. OpenRouter reports what it charged. For the others Echo multiplies what was used by their list price, so free tiers and plan credits are not taken off."
        + (costs.includesEstimates
          ? " Dictations from before this version are estimated from their length, without any writing or agents."
          : ""))
    costTable(
      "Cost by model", column: "Model", lines: costs.byModel, color: { _ in Color.accentColor },
      name: StatisticsModelName.cost, detail: nil)
  }

  private func costsOverTime(_ costs: CostSummary) -> some View {
    let unit: Calendar.Component = costs.isWeekly ? .weekOfYear : .day
    return StatisticsSection(costs.isWeekly ? "Cost per week" : "Cost per day") {
      HStack(spacing: 14) {
        ForEach(costs.groups) { group in
          StatisticsLegendItem(group.label) { swatch(group.color) }
        }
      }
    } content: {
      Chart {
        ForEach(costs.buckets) { bucket in
          BarMark(
            x: .value("Date", bucket.start, unit: unit),
            y: .value("Cost", bucket.cost),
            width: .ratio(0.8)
          )
          .foregroundStyle(bucket.group.color)
          .opacity(hoveredColumn(costs).map { $0 == bucket.start } ?? true ? 1 : 0.4)
          .accessibilityLabel(
            "\(bucket.start.formatted(.dateTime.day().month(.wide))), \(bucket.group.label)")
          .accessibilityValue(StatisticsFormat.cost(bucket.cost))
        }
      }
      .chartXScale(domain: costDomain(costs, unit: unit))
      .chartXSelection(value: $hoveredCostDate)
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 5)) { _ in
          AxisValueLabel(format: .dateTime.day().month(.abbreviated))
        }
      }
      .chartYAxis {
        AxisMarks(values: .automatic(desiredCount: 3)) { value in
          AxisGridLine()
          AxisValueLabel { Text(StatisticsFormat.cost(value.as(Double.self) ?? 0)) }
        }
      }
      .frame(height: 150)
      // One line whatever the pointer is over, so nothing below moves.
      Text(costReadout(costs)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
  }

  /// Every column, so a range with little spending still lines up with the activity chart.
  private func costDomain(_ costs: CostSummary, unit: Calendar.Component) -> ClosedRange<Date> {
    let first = costs.columns.first ?? Date()
    let last = costs.columns.last ?? first
    return first...(Calendar.current.date(byAdding: unit, value: 1, to: last) ?? last)
  }

  private func hoveredColumn(_ costs: CostSummary) -> Date? {
    hoveredCostDate.flatMap { date in costs.columns.last { $0 <= date } }
  }

  /// The column under the pointer, or the dearest one.
  private func costReadout(_ costs: CostSummary) -> String {
    let totals = Dictionary(grouping: costs.buckets, by: \.start)
      .mapValues { $0.reduce(0) { $0 + $1.cost } }
    func title(_ start: Date) -> String {
      (costs.isWeekly ? "week of " : "") + start.formatted(.dateTime.day().month(.abbreviated))
    }
    if let column = hoveredColumn(costs) {
      let parts = costs.buckets.filter { $0.start == column }
        .map { "\($0.group.label.lowercased()) \(StatisticsFormat.cost($0.cost))" }
      let total = "\(title(column)): \(StatisticsFormat.cost(totals[column] ?? 0))"
      let readout = parts.isEmpty ? total : "\(total) (\(parts.joined(separator: ", ")))"
      return readout.prefix(1).uppercased() + readout.dropFirst()
    }
    guard let dearest = totals.max(by: { $0.value < $1.value }) else { return "" }
    return "Highest: \(title(dearest.key)), \(StatisticsFormat.cost(dearest.value))."
  }

  private func costTable<Key: Hashable>(
    _ title: String, column: String, lines: [CostSummary.Line<Key>],
    color: @escaping (Key) -> Color, name: @escaping (Key) -> StatisticsModelName, detail: String?
  ) -> some View {
    let scale = StatisticsFormat.niceCeiling(lines.map(\.cost).max() ?? 0)
    return StatisticsSection(title) {
      EmptyView()
    } content: {
      VStack(alignment: .leading, spacing: 0) {
        tableHeader(
          column, scaleEnd: StatisticsFormat.cost(scale), figures: ["Cost", "Per 1,000", "Requests"])
        ForEach(lines, id: \.key) { line in
          Divider()
          StatisticsRow(
            name: modelName(name(line.key), earlyEstimate: false),
            bar: StatisticsBar(value: line.cost, scale: scale, color: color(line.key)),
            figures: [
              StatisticsFormat.cost(line.cost), StatisticsFormat.cost(line.perThousand),
              line.requests.formatted(),
            ],
            dimmedFrom: 1
          )
          .padding(.vertical, 7)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(name(line.key).label)
          .accessibilityValue("\(StatisticsFormat.cost(line.cost)), \(line.requests) requests")
        }
        if let detail {
          Divider()
          footnote(detail)
        }
      }
    }
  }

  // MARK: - Speed

  private func speedSection(
    _ title: String, detail: String, whenEmpty: String, speeds: [StatisticsSummary.ModelSpeed],
    name: @escaping (String) -> StatisticsModelName
  ) -> some View {
    let scale = StatisticsFormat.niceCeiling(speeds.compactMap(\.slow).max() ?? 0)
    return StatisticsSection(title) {
      HStack(spacing: 14) {
        StatisticsLegendItem("Typical") { swatch(Color.accentColor) }
        StatisticsLegendItem("Slow: 1 dictation in 10 takes longer") {
          swatch(Color.accentColor.opacity(0.35))
        }
      }
    } content: {
      if speeds.isEmpty {
        note(whenEmpty)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          tableHeader(
            scaleEnd: StatisticsFormat.axisSeconds(scale), figures: ["Typical", "Slow", "Dictations"])
          ForEach(speeds) { speed in
            Divider()
            speedRow(speed, name: name(speed.model), scale: scale)
          }
          Divider()
          footnote(detail)
        }
      }
    }
  }

  @ViewBuilder
  private func speedRow(
    _ speed: StatisticsSummary.ModelSpeed, name: StatisticsModelName, scale: Double
  ) -> some View {
    if let typical = speed.typical, let slow = speed.slow {
      StatisticsRow(
        name: modelName(name, earlyEstimate: speed.isEarlyEstimate),
        bar: StatisticsRangeBar(typical: typical, slow: slow, scale: scale),
        figures: [
          StatisticsFormat.seconds(typical), StatisticsFormat.seconds(slow),
          speed.count.formatted(),
        ],
        dimmedFrom: 1
      )
      .padding(.vertical, 7)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(name.label)
      .accessibilityValue(
        "Typical \(StatisticsFormat.seconds(typical)), slow \(StatisticsFormat.seconds(slow)), \(speed.count) dictations"
      )
    } else {
      // Clean-up was not timed before this version.
      StatisticsRow(
        name: modelName(name, earlyEstimate: false),
        bar: Text("Not timed yet. Echo times clean-up from this version on.")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true),
        figures: ["", "", speed.count.formatted()],
        dimmedFrom: 1
      )
      .padding(.vertical, 7)
    }
  }

  // MARK: - Responsiveness

  /// Waits measured from the shortcut itself, which the speed sections below cannot see:
  /// starting the mic, stopping it, routing, clean-up failures and the paste.
  private func responsivenessSection(_ figures: StatisticsSummary.Responsiveness) -> some View {
    let groups: [(title: String, rows: [StatisticsSummary.LatencyFigure], name: (String) -> String)] = [
      ("Shortcut to mic ready", figures.micReady, { $0 }),
      ("Shortcut to first audio", figures.firstAudio.map { [$0] } ?? [], { $0 }),
      ("Stop to text", figures.stopToPaste.map { [$0] } ?? [], { $0 }),
      ("Stop to text by recording length", figures.stopToPasteByLength, { $0 }),
      ("Stop to text by transcription model", figures.stopToPasteByModel, {
        StatisticsModelName.transcription($0).label
      }),
      ("Stop to text by clean-up", figures.stopToPasteByCleanup, {
        StatisticsModelName.cleanup($0).label
      }),
      ("Stop to text by connection", figures.stopToPasteByConnection, { $0 }),
      ("Stop to text by transcription path", figures.stopToPasteByPath, {
        switch TranscriptionPath(rawValue: $0) {
        case .batch: return "Upload after stop"
        case .live: return "Live"
        case .liveFallback: return "Live, fell back to upload"
        case nil: return $0
        }
      }),
    ].filter { !$0.rows.isEmpty }
    let scale = StatisticsFormat.niceCeiling(
      groups.flatMap(\.rows).compactMap(\.p95).max() ?? 0)
    var counts: [String] = []
    if figures.failures > 0 { counts.append("\(figures.failures) failed") }
    if figures.modelFallbacks > 0 { counts.append("\(figures.modelFallbacks) fell back to another model") }
    if figures.liveAttempts > 0 {
      counts.append("\(figures.liveFallbacks) of \(figures.liveAttempts) live transcriptions fell back to upload")
    }

    return StatisticsSection("Responsiveness") {
      HStack(spacing: 14) {
        StatisticsLegendItem("Typical") { swatch(Color.accentColor) }
        StatisticsLegendItem("Slow: 1 dictation in 20 takes longer") {
          swatch(Color.accentColor.opacity(0.35))
        }
      }
    } content: {
      VStack(alignment: .leading, spacing: 0) {
        tableHeader(
          scaleEnd: StatisticsFormat.axisSeconds(scale), figures: ["Typical", "Slow", "Dictations"])
        ForEach(groups, id: \.title) { group in
          Divider()
          Text(group.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.top, 8).padding(.bottom, 2)
          ForEach(group.rows) { figure in
            latencyRow(figure, name: group.name(figure.label), scale: scale)
          }
        }
        Divider()
        footnote(
          "Measured from the shortcut, so it includes starting and stopping the mic, picking the profile, clean-up (failed attempts too) and inserting the text. Stop to text counts only dictations whose text was inserted; notes, agents, retries and cancelled dictations are left out. Dictations from before this version are not included."
            + (counts.isEmpty ? "" : " Of the measured dictations: " + counts.joined(separator: ", ") + "."))
      }
    }
  }

  @ViewBuilder
  private func latencyRow(
    _ figure: StatisticsSummary.LatencyFigure, name: String, scale: Double
  ) -> some View {
    if let median = figure.median, let p95 = figure.p95 {
      StatisticsRow(
        name: modelName(
          StatisticsModelName(label: name, provider: nil), earlyEstimate: figure.isEarlyEstimate),
        bar: StatisticsRangeBar(typical: median, slow: p95, scale: scale),
        figures: [
          StatisticsFormat.seconds(median), StatisticsFormat.seconds(p95), figure.count.formatted(),
        ],
        dimmedFrom: 1
      )
      .padding(.vertical, 5)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(name)
      .accessibilityValue(
        "Typical \(StatisticsFormat.seconds(median)), slow \(StatisticsFormat.seconds(p95)), \(figure.count) dictations"
      )
    }
  }

  // MARK: - Trouble

  private func troubleSection(
    _ title: String, detail: String, troubles: [StatisticsSummary.ModelTrouble],
    name: @escaping (String) -> StatisticsModelName, fallsBack: Bool
  ) -> some View {
    let scale = StatisticsFormat.niceCeiling(
      troubles.map { $0.fellBackRate + $0.failedRate }.max() ?? 0)
    return StatisticsSection(title) {
      HStack(spacing: 14) {
        if fallsBack {
          StatisticsLegendItem("Fell back to Whisper Turbo") {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          }
        }
        StatisticsLegendItem("Failed") {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
      }
    } content: {
      if troubles.isEmpty {
        note(
          "Echo records \(fallsBack ? "fallbacks and failures" : "clean-up failures") from this version on. They will appear here after your next dictations."
        )
      } else {
        VStack(alignment: .leading, spacing: 0) {
          tableHeader(
            scaleEnd: StatisticsFormat.percent(scale),
            figures: [fallsBack ? "Fell back" : "", "Failed", "Dictations"])
          ForEach(troubles) { trouble in
            Divider()
            troubleRow(trouble, name: name(trouble.model), scale: scale, fallsBack: fallsBack)
          }
          Divider()
          footnote(detail)
        }
      }
    }
  }

  private func troubleRow(
    _ trouble: StatisticsSummary.ModelTrouble, name: StatisticsModelName, scale: Double,
    fallsBack: Bool
  ) -> some View {
    StatisticsRow(
      name: modelName(name, earlyEstimate: trouble.isEarlyEstimate),
      bar: StatisticsTroubleBar(
        fellBack: trouble.fellBackRate, failed: trouble.failedRate, scale: scale),
      figures: [
        fallsBack ? StatisticsFormat.percent(trouble.fellBackRate) : "",
        StatisticsFormat.percent(trouble.failedRate), trouble.count.formatted(),
      ],
      dimmedFrom: 2
    )
    .padding(.vertical, 7)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(name.label)
    .accessibilityValue(
      (fallsBack ? "Fell back \(StatisticsFormat.percent(trouble.fellBackRate)), " : "")
        + "failed \(StatisticsFormat.percent(trouble.failedRate)), \(trouble.count) dictations")
  }

  // MARK: - Pieces

  private func modelName(_ name: StatisticsModelName, earlyEstimate: Bool) -> some View {
    let detail = [name.provider, earlyEstimate ? "early estimate" : nil].compactMap { $0 }
    return VStack(alignment: .leading, spacing: 1) {
      Text(name.label).lineLimit(2)
      if !detail.isEmpty {
        Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  /// Column titles, with the two ends of the bar scale over the bars.
  private func tableHeader(_ column: String = "Model", scaleEnd: String, figures: [String]) -> some View {
    StatisticsRow(
      name: Text(column),
      bar: HStack {
        Text("0")
        Spacer()
        Text(scaleEnd)
      },
      figures: figures
    )
    .font(.caption).foregroundStyle(.secondary)
    .padding(.bottom, 6)
  }

  private func footnote(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
  }

  private func note(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary).padding(.vertical, 7)
  }

  private func swatch(_ color: Color) -> some View {
    RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
  }
}

// MARK: - Layout

/// A titled block: the title and an accessory (a control or a legend) above a card.
private struct StatisticsSection<Accessory: View, Content: View>: View {
  let title: String
  let accessory: Accessory
  let content: Content

  init(
    _ title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.accessory = accessory()
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .center) {
        Text(title).font(.headline)
        Spacer(minLength: 12)
        accessory
      }
      .frame(minHeight: 24)
      .padding(.horizontal, 2)
      StatisticsCard { VStack(alignment: .leading, spacing: 8) { content } }
    }
  }
}

/// The rounded box Settings' grouped forms use, for content that isn't a form.
private struct StatisticsCard<Content: View>: View {
  var padding: CGFloat = 14
  @ViewBuilder let content: Content

  var body: some View {
    content
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .mainCard()
  }
}

private struct StatisticsLegendItem<Key: View>: View {
  let label: String
  let key: Key

  init(_ label: String, @ViewBuilder key: () -> Key) {
    self.label = label
    self.key = key()
  }

  var body: some View {
    HStack(spacing: 5) {
      key
      Text(label)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }
}

/// One line of a model table: name, a bar on a shared scale, then three right-aligned figures.
private struct StatisticsRow<Name: View, Bar: View>: View {
  let name: Name
  let bar: Bar
  let figures: [String]
  /// Figures from this index on are secondary.
  var dimmedFrom: Int = 3

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      name.frame(width: 170, alignment: .leading)
      bar.frame(maxWidth: .infinity, alignment: .leading)
      ForEach(Array(figures.enumerated()), id: \.offset) { index, figure in
        Text(figure)
          .monospacedDigit()
          .foregroundStyle(index >= dimmedFrom ? .secondary : .primary)
          .frame(width: index == 2 ? 66 : 54, alignment: .trailing)
      }
    }
  }
}

/// The typical wait as a solid bar, running on in a lighter shade to the slow wait.
private struct StatisticsRangeBar: View {
  let typical: Double
  let slow: Double
  let scale: Double

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      ZStack(alignment: .leading) {
        end.fill(Color.accentColor.opacity(0.35))
          .frame(width: max(2, width * min(1, slow / scale)))
        end.fill(Color.accentColor)
          .frame(width: max(2, width * min(1, typical / scale)))
      }
    }
    .frame(height: 10)
  }

  private var end: UnevenRoundedRectangle {
    UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
  }
}

private struct StatisticsBar: View {
  let value: Double
  let scale: Double
  let color: Color

  var body: some View {
    GeometryReader { geometry in
      UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
        .fill(color)
        .frame(width: max(2, geometry.size.width * min(1, value / scale)))
    }
    .frame(height: 10)
  }
}

extension CostGroup {
  /// Told apart under colour blindness in this order, in both appearances.
  fileprivate var color: Color {
    switch self {
    case .transcription: return Self.color(light: 0x257DE0, dark: 0x338CED)
    case .cleanup: return Self.color(light: 0xF47230, dark: 0xE76624)
    case .writing: return Self.color(light: 0x00B894, dark: 0x00A888)
    case .agents: return Self.color(light: 0xF2A600, dark: 0xD28E05)
    case .other: return Color(nsColor: .systemGray)
    }
  }

  private static func color(light: Int, dark: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
          blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
      })
  }
}

/// Fallbacks then failures, end to end, as shares of a model's dictations.
private struct StatisticsTroubleBar: View {
  let fellBack: Double
  let failed: Double
  let scale: Double

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      HStack(spacing: 2) {
        if fellBack > 0 {
          Rectangle().fill(.orange).frame(width: max(2, width * min(1, fellBack / scale)))
        }
        if failed > 0 {
          UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
            .fill(.red)
            .frame(width: max(2, width * min(1, failed / scale)))
        }
      }
    }
    .frame(height: 10)
  }
}

// MARK: - Formatting

enum StatisticsFormat {
  static func seconds(_ value: Double?) -> String {
    guard let value else { return "–" }
    return String(format: value < 9.995 ? "%.2f s" : "%.1f s", value)
  }

  static func axisSeconds(_ value: Double) -> String {
    "\(value.formatted(.number.precision(.fractionLength(0...2)))) s"
  }

  /// US dollars: cents from ten cents up, two significant digits below, where most single
  /// dictations are.
  static func cost(_ dollars: Double) -> String {
    if dollars == 0 { return "$0" }
    if dollars < 0.0001 { return "<$0.0001" }
    if dollars >= 100 { return "$" + dollars.formatted(.number.precision(.fractionLength(0))) }
    if dollars >= 0.095 { return "$" + dollars.formatted(.number.precision(.fractionLength(2))) }
    return "$" + dollars.formatted(.number.precision(.significantDigits(1...2)))
  }

  /// A rate from 0 to 1 as a percentage with one decimal: "3.4%".
  static func percent(_ rate: Double) -> String {
    if rate == 0 { return "0%" }
    if rate < 0.001 { return "<0.1%" }
    return "\((rate * 100).formatted(.number.precision(.fractionLength(0...1))))%"
  }

  /// A share from 0 to 1 as a whole percentage, for chart labels.
  static func share(_ share: Double) -> String {
    if share == 0 { return "" }
    return share < 0.005 ? "<1%" : "\(Int((share * 100).rounded()))%"
  }

  static func compact(_ count: Int) -> String {
    guard count >= 10_000 else { return count.formatted() }
    let thousands = Double(count) / 1_000
    return String(format: count >= 100_000 ? "%.0fK" : "%.1fK", thousands)
  }

  static func duration(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes >= 600 { return "\(Int((seconds / 3_600).rounded())) h" }
    if minutes >= 60 { return "\(minutes / 60) h \(minutes % 60) min" }
    return "\(minutes) min"
  }

  /// The next round number at or above `value`, for the end of a bar scale.
  static func niceCeiling(_ value: Double) -> Double {
    guard value > 0 else { return 1 }
    let power = pow(10, (log10(value)).rounded(.down))
    let fraction = value / power
    let step = [1, 1.5, 2, 3, 4, 5, 6, 8, 10].first { fraction <= $0 + 1e-9 } ?? 10
    return step * power
  }
}
