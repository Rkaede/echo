import Foundation

/// One dictation's figures for Statistics. It carries no transcript text.
struct DictationStat: Equatable {
  let timestamp: Date
  /// Length of the recording, in seconds.
  let duration: TimeInterval
  let wordCount: Int
  /// The model that produced the text: the fallback's, when there was one.
  let modelUsed: String
  /// The model the profile asked for. `nil` before schema v9, which is also when failures and
  /// fallbacks started being recorded.
  let requestedModel: String?
  /// From the end of the recording to the transcript, including a failed first attempt.
  let transcriptionTime: TimeInterval
  let didFail: Bool
  let cleanupModel: String?
  /// `nil` before schema v9.
  let cleanupTime: TimeInterval?
  let cleanupFailed: Bool
  // Schema v11. Nil for rows from before, which stay unknown rather than counting as zero.
  /// Start shortcut to capture started.
  var micReadyLatency: TimeInterval? = nil
  /// Start shortcut to the first recorded audio.
  var firstAudioLatency: TimeInterval? = nil
  /// Stop shortcut to Cmd+V posted. Only successful dictation pastes have one.
  var stopToPasteLatency: TimeInterval? = nil
  var inputWireless: Bool? = nil
  var connectionReused: Bool? = nil
  var transcriptionPath: TranscriptionPath? = nil

  /// The model this dictation counts towards: the one the user chose.
  var chosenModel: String { requestedModel ?? modelUsed }
  var fellBack: Bool { !didFail && requestedModel != nil && requestedModel != modelUsed }
}

enum StatisticsRange: Int, CaseIterable, Identifiable {
  case week = 7
  case month = 30
  case allTime = 0

  var id: Int { rawValue }
  var days: Int? { self == .allTime ? nil : rawValue }

  var label: String {
    switch self {
    case .week: return "7 days"
    case .month: return "30 days"
    case .allTime: return "All time"
    }
  }

  /// Rows are fetched from here, so the period before the range can be compared with it.
  func fetchStart(now: Date) -> Date? {
    days.map { now.addingTimeInterval(-Double($0) * 2 * 86_400) }
  }
}

/// Everything the Statistics pane shows for one range, worked out from `DictationStat` rows.
struct StatisticsSummary: Equatable {
  struct ActivityBucket: Equatable, Identifiable {
    let start: Date
    let count: Int
    var id: Date { start }
  }

  struct LengthBucket: Equatable, Identifiable {
    let label: String
    let count: Int
    /// Share of the successful dictations, 0 to 1.
    let share: Double
    var id: String { label }
  }

  struct ModelSpeed: Equatable, Identifiable {
    let model: String
    /// Dictations that used the model in the range.
    let count: Int
    /// Dictations with a recorded time; fewer than `count` for clean-up before schema v9.
    let timedCount: Int
    /// The median wait, in seconds.
    let typical: Double?
    /// The wait nine dictations in ten beat (90th percentile).
    let slow: Double?
    var id: String { model }
    var isEarlyEstimate: Bool { timedCount > 0 && timedCount < StatisticsSummary.earlyEstimateBelow }
  }

  struct ModelTrouble: Equatable, Identifiable {
    let model: String
    /// Dictations since failures and fallbacks were recorded.
    let count: Int
    let fellBack: Int
    let failed: Int
    var id: String { model }
    var fellBackRate: Double { count > 0 ? Double(fellBack) / Double(count) : 0 }
    var failedRate: Double { count > 0 ? Double(failed) / Double(count) : 0 }
    var isEarlyEstimate: Bool { count < StatisticsSummary.earlyEstimateBelow }
  }

  /// The median and 95th percentile of one group of waits, with how many it is based on.
  struct LatencyFigure: Equatable, Identifiable {
    let label: String
    let count: Int
    let median: Double?
    let p95: Double?
    var id: String { label }
    var isEarlyEstimate: Bool { count < StatisticsSummary.earlyEstimateBelow }
  }

  /// How long the user waits at either end of a dictation, measured from the shortcut. Only
  /// rows recorded since schema v11 count; older rows are unknown, not zero.
  struct Responsiveness: Equatable {
    /// Start shortcut to mic ready, split by wired and wireless input.
    let micReady: [LatencyFigure]
    /// Start shortcut to the first recorded audio.
    let firstAudio: LatencyFigure?
    /// Stop shortcut to paste posted, all successful dictation pastes.
    let stopToPaste: LatencyFigure?
    let stopToPasteByLength: [LatencyFigure]
    let stopToPasteByModel: [LatencyFigure]
    let stopToPasteByCleanup: [LatencyFigure]
    let stopToPasteByConnection: [LatencyFigure]
    let stopToPasteByPath: [LatencyFigure]
    /// Measured dictations that tried a live transcription, and how many of them fell back
    /// to uploading the recording.
    let liveAttempts: Int
    let liveFallbacks: Int
    /// Measured dictations whose transcription fell back to another model.
    let modelFallbacks: Int
    /// Measured dictations that failed.
    let failures: Int

    var isEmpty: Bool { micReady.isEmpty && stopToPaste == nil && failures == 0 }
  }

  static let stopToPasteLengthEdges: [Double] = [10, 30]
  static let stopToPasteLengthLabels = ["Under 10 s", "10–30 s", "30 s and over"]

  /// Below this many dictations a figure is marked as an early estimate.
  static let earlyEstimateBelow = 50
  /// Typing speed that "Time saved" compares dictation with.
  static let typingWordsPerMinute = 40.0

  static let wordEdges = [10, 25, 50, 100, 200]
  static let wordLabels = ["1–9", "10–24", "25–49", "50–99", "100–199", "200+"]
  static let secondEdges = [5, 10, 20, 40, 80]
  static let secondLabels = ["Under 5", "5–10", "10–20", "20–40", "40–80", "80+"]

  /// Successful dictations in the range.
  let dictations: Int
  /// Successful dictations in the period of the same length before it; `nil` for all time.
  let previousDictations: Int?
  let firstDictation: Date?
  let words: Int
  let audioSeconds: TimeInterval
  /// Median wait from the end of the recording to the text, clean-up included where timed.
  let typicalWait: Double?
  let activity: [ActivityBucket]
  let activityIsWeekly: Bool
  let lengthByWords: [LengthBucket]
  let lengthBySeconds: [LengthBucket]
  let longestWords: Int
  let longestSeconds: Int
  let transcriptionSpeed: [ModelSpeed]
  let cleanupSpeed: [ModelSpeed]
  let transcriptionTrouble: [ModelTrouble]
  let cleanupTrouble: [ModelTrouble]
  let responsiveness: Responsiveness

  var isEmpty: Bool { dictations == 0 && transcriptionTrouble.isEmpty }

  /// Seconds saved against typing the same words.
  var timeSaved: TimeInterval {
    max(0, Double(words) / Self.typingWordsPerMinute * 60 - audioSeconds)
  }

  var wordsPerDictation: Int { dictations > 0 ? Int((Double(words) / Double(dictations)).rounded()) : 0 }

  /// Dictations in the range that recorded whether they failed (schema v9 on), failed or not.
  var trackedDictations: Int { transcriptionTrouble.reduce(0) { $0 + $1.count } }
  var failedDictations: Int { transcriptionTrouble.reduce(0) { $0 + $1.failed } }

  /// Share of the tracked dictations whose transcription failed, 0 to 1; `nil` with none tracked.
  var failureRate: Double? {
    trackedDictations > 0 ? Double(failedDictations) / Double(trackedDictations) : nil
  }

  /// Change in dictations against the period before, as a fraction; `nil` with nothing to compare.
  var dictationChange: Double? {
    guard let previousDictations, previousDictations > 0 else { return nil }
    return Double(dictations - previousDictations) / Double(previousDictations)
  }

  static func make(
    rows: [DictationStat], range: StatisticsRange, now: Date = Date(),
    calendar: Calendar = .current
  ) -> StatisticsSummary {
    let today = calendar.startOfDay(for: now)
    var current = rows
    var previous: [DictationStat]?
    if let days = range.days {
      let start = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
      let previousStart = calendar.date(byAdding: .day, value: -days, to: start) ?? start
      current = rows.filter { $0.timestamp >= start }
      previous = rows.filter { $0.timestamp >= previousStart && $0.timestamp < start }
    }
    let succeeded = current.filter { !$0.didFail }

    // Activity: a column a day, or a column a week once all time spans more than a month.
    var activity: [ActivityBucket] = []
    var weekly = false
    if let first = succeeded.first?.timestamp {
      var start = calendar.startOfDay(for: first)
      if let days = range.days {
        start = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
      } else if let span = calendar.dateComponents([.day], from: start, to: today).day, span > 31 {
        weekly = true
        start = calendar.dateInterval(of: .weekOfYear, for: first)?.start ?? start
      }
      let step: Calendar.Component = weekly ? .weekOfYear : .day
      var counts: [Date: Int] = [:]
      for row in succeeded {
        let key = weekly
          ? calendar.dateInterval(of: .weekOfYear, for: row.timestamp)?.start ?? start
          : calendar.startOfDay(for: row.timestamp)
        counts[key, default: 0] += 1
      }
      var cursor = start
      while cursor <= today {
        activity.append(ActivityBucket(start: cursor, count: counts[cursor] ?? 0))
        guard let next = calendar.date(byAdding: step, value: 1, to: cursor) else { break }
        cursor = next
      }
    }

    func buckets(_ values: [Double], edges: [Int], labels: [String]) -> [LengthBucket] {
      var counts = Array(repeating: 0, count: labels.count)
      for value in values {
        counts[edges.firstIndex { value < Double($0) } ?? edges.count] += 1
      }
      return zip(labels, counts).map {
        LengthBucket(
          label: $0, count: $1, share: values.isEmpty ? 0 : Double($1) / Double(values.count))
      }
    }

    func speeds(
      _ rows: [DictationStat], model: (DictationStat) -> String?, time: (DictationStat) -> Double?
    ) -> [ModelSpeed] {
      Dictionary(grouping: rows.filter { model($0) != nil }, by: { model($0)! })
        .map { name, group in
          let times = group.compactMap(time)
          return ModelSpeed(
            model: name, count: group.count, timedCount: times.count,
            typical: percentile(times, 0.5), slow: percentile(times, 0.9))
        }
        .sorted { ($0.typical ?? .infinity, $0.model) < ($1.typical ?? .infinity, $1.model) }
    }

    func byTrouble(_ a: ModelTrouble, _ b: ModelTrouble) -> Bool {
      (b.fellBackRate + b.failedRate, a.model) < (a.fellBackRate + a.failedRate, b.model)
    }

    // Failures and fallbacks exist only for rows written since schema v9, so older rows
    // would water the rates down.
    let recorded = current.filter { $0.requestedModel != nil }
    let transcriptionTrouble = Dictionary(grouping: recorded, by: \.chosenModel)
      .map { name, group in
        ModelTrouble(
          model: name, count: group.count, fellBack: group.filter(\.fellBack).count,
          failed: group.filter(\.didFail).count)
      }
      .sorted(by: byTrouble)
    let cleaned = recorded.filter { $0.cleanupModel != nil && ($0.cleanupTime != nil || $0.cleanupFailed) }
    let cleanupTrouble = Dictionary(grouping: cleaned, by: { $0.cleanupModel! })
      .map { name, group in
        ModelTrouble(
          model: name, count: group.count, fellBack: 0, failed: group.filter(\.cleanupFailed).count)
      }
      .sorted(by: byTrouble)

    return StatisticsSummary(
      dictations: succeeded.count,
      previousDictations: previous.map { $0.filter { !$0.didFail }.count },
      firstDictation: succeeded.first?.timestamp,
      words: succeeded.reduce(0) { $0 + $1.wordCount },
      audioSeconds: succeeded.reduce(0) { $0 + $1.duration },
      typicalWait: percentile(
        succeeded.map { $0.transcriptionTime + ($0.cleanupFailed ? 0 : $0.cleanupTime ?? 0) }, 0.5),
      activity: activity,
      activityIsWeekly: weekly,
      lengthByWords: buckets(
        succeeded.map { Double($0.wordCount) }, edges: wordEdges, labels: wordLabels),
      lengthBySeconds: buckets(
        succeeded.map(\.duration), edges: secondEdges, labels: secondLabels),
      longestWords: succeeded.map(\.wordCount).max() ?? 0,
      longestSeconds: Int((succeeded.map(\.duration).max() ?? 0).rounded()),
      transcriptionSpeed: speeds(succeeded, model: { $0.chosenModel }, time: { $0.transcriptionTime }),
      cleanupSpeed: speeds(
        succeeded.filter { !$0.cleanupFailed }, model: { $0.cleanupModel }, time: { $0.cleanupTime }),
      transcriptionTrouble: transcriptionTrouble,
      cleanupTrouble: cleanupTrouble,
      responsiveness: makeResponsiveness(current))
  }

  static func latencyFigure(_ label: String, _ values: [Double]) -> LatencyFigure? {
    guard !values.isEmpty else { return nil }
    return LatencyFigure(
      label: label, count: values.count, median: percentile(values, 0.5),
      p95: percentile(values, 0.95))
  }

  static func makeResponsiveness(_ rows: [DictationStat]) -> Responsiveness {
    let measured = rows.filter { $0.transcriptionPath != nil || $0.micReadyLatency != nil }

    let micReady = [
      latencyFigure(
        "Wired", measured.filter { $0.inputWireless == false }.compactMap(\.micReadyLatency)),
      latencyFigure(
        "Wireless", measured.filter { $0.inputWireless == true }.compactMap(\.micReadyLatency)),
    ].compactMap { $0 }

    let pasted = measured.filter { !$0.didFail && $0.stopToPasteLatency != nil }
    func grouped(_ key: (DictationStat) -> String?) -> [LatencyFigure] {
      Dictionary(grouping: pasted.filter { key($0) != nil }, by: { key($0)! })
        .compactMap { latencyFigure($0.key, $0.value.compactMap(\.stopToPasteLatency)) }
        .sorted { ($0.median ?? .infinity, $0.label) < ($1.median ?? .infinity, $1.label) }
    }
    func lengthLabel(_ row: DictationStat) -> String {
      let index = stopToPasteLengthEdges.firstIndex { row.duration < $0 }
        ?? stopToPasteLengthEdges.count
      return stopToPasteLengthLabels[index]
    }
    let byLength = stopToPasteLengthLabels.compactMap { label in
      latencyFigure(
        label, pasted.filter { lengthLabel($0) == label }.compactMap(\.stopToPasteLatency))
    }

    return Responsiveness(
      micReady: micReady,
      firstAudio: latencyFigure("All", measured.compactMap(\.firstAudioLatency)),
      stopToPaste: latencyFigure("All", pasted.compactMap(\.stopToPasteLatency)),
      stopToPasteByLength: byLength,
      stopToPasteByModel: grouped { $0.modelUsed.isEmpty ? nil : $0.modelUsed },
      stopToPasteByCleanup: grouped {
        guard let model = $0.cleanupModel else { return "No clean-up" }
        return $0.cleanupFailed ? "Clean-up failed" : model
      },
      stopToPasteByConnection: grouped {
        $0.connectionReused.map { $0 ? "Reused connection" : "New connection" }
      },
      stopToPasteByPath: grouped { $0.transcriptionPath?.rawValue },
      liveAttempts: measured.filter { $0.transcriptionPath == .live || $0.transcriptionPath == .liveFallback }.count,
      liveFallbacks: measured.filter { $0.transcriptionPath == .liveFallback }.count,
      modelFallbacks: measured.filter(\.fellBack).count,
      failures: measured.filter(\.didFail).count)
  }

  /// Linear-interpolated percentile; `nil` for no values.
  static func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let position = Double(sorted.count - 1) * p
    let lower = Int(position.rounded(.down)), upper = Int(position.rounded(.up))
    return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
  }
}

/// How Statistics names a model: its label and the provider it runs on.
struct StatisticsModelName: Equatable {
  let label: String
  let provider: String?

  static func transcription(_ id: String) -> StatisticsModelName {
    guard let option = TranscriptionData.option(for: id) else {
      return StatisticsModelName(label: id, provider: nil)
    }
    return StatisticsModelName(label: option.label, provider: option.provider.displayName)
  }

  static func cleanup(_ id: String) -> StatisticsModelName {
    guard let option = PostProcessingModelOption.allOptions.first(where: { $0.value == id }) else {
      return StatisticsModelName(label: id, provider: nil)
    }
    return StatisticsModelName(label: option.label, provider: option.provider.displayName)
  }
}
