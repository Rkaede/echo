import XCTest

@testable import Echo

final class StatisticsSummaryXCTests: XCTestCase {
  private var calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.firstWeekday = 2
    return calendar
  }()
  /// Wednesday 2 December 2026, midday UTC.
  private let now = Date(timeIntervalSince1970: 1_796_212_800)

  private func stat(
    daysAgo: Double = 0, duration: TimeInterval = 10, words: Int = 15,
    used: String = "whisper-large-v3-turbo", requested: String? = "whisper-large-v3-turbo",
    time: TimeInterval = 0.4, failed: Bool = false, cleanup: String? = nil,
    cleanupTime: TimeInterval? = nil, cleanupFailed: Bool = false
  ) -> DictationStat {
    DictationStat(
      timestamp: now.addingTimeInterval(-daysAgo * 86_400), duration: duration, wordCount: words,
      modelUsed: used, requestedModel: requested, transcriptionTime: time, didFail: failed,
      cleanupModel: cleanup, cleanupTime: cleanupTime, cleanupFailed: cleanupFailed)
  }

  private func summary(_ rows: [DictationStat], _ range: StatisticsRange = .allTime)
    -> StatisticsSummary
  {
    StatisticsSummary.make(
      rows: rows.sorted { $0.timestamp < $1.timestamp }, range: range, now: now, calendar: calendar)
  }

  // MARK: - Percentiles

  func testPercentileInterpolatesBetweenValues() {
    XCTAssertNil(StatisticsSummary.percentile([], 0.5))
    XCTAssertEqual(StatisticsSummary.percentile([3], 0.9), 3)
    XCTAssertEqual(StatisticsSummary.percentile([4, 1, 3, 2], 0.5), 2.5)
    XCTAssertEqual(StatisticsSummary.percentile(Array(stride(from: 0.0, through: 10, by: 1)), 0.9), 9)
  }

  // MARK: - Ranges

  func testRangeCountsItsDaysAndComparesWithThePeriodBefore() {
    let rows = [0.1, 1, 6, 6.9, 8, 13, 20].map { stat(daysAgo: $0) }
    let week = summary(rows, .week)

    // Seven calendar days ending today: today and the six before it.
    XCTAssertEqual(week.dictations, 3)
    XCTAssertEqual(week.previousDictations, 3)
    XCTAssertEqual(week.dictationChange, 0)
    XCTAssertEqual(week.activity.count, 7)
    XCTAssertFalse(week.activityIsWeekly)
    XCTAssertEqual(week.activity.last?.count, 1)

    let all = summary(rows)
    XCTAssertEqual(all.dictations, 7)
    XCTAssertNil(all.previousDictations)
    XCTAssertNil(all.dictationChange)
  }

  func testAllTimeGroupsByWeekOnceItSpansMoreThanAMonth() {
    let all = summary([stat(daysAgo: 40), stat(daysAgo: 39), stat(daysAgo: 0)])

    XCTAssertTrue(all.activityIsWeekly)
    XCTAssertEqual(all.activity.first?.count, 2)
    XCTAssertEqual(all.activity.last?.count, 1)
    XCTAssertEqual(all.activity.reduce(0) { $0 + $1.count }, 3)
  }

  func testFetchStartCoversThePeriodBefore() {
    XCTAssertNil(StatisticsRange.allTime.fetchStart(now: now))
    XCTAssertEqual(StatisticsRange.week.fetchStart(now: now), now.addingTimeInterval(-14 * 86_400))
  }

  // MARK: - Totals and lengths

  func testTotalsLeaveOutFailedDictations() {
    let all = summary([
      stat(duration: 30, words: 60, time: 0.4, cleanup: "google/gemini-3.5-flash-lite", cleanupTime: 0.6),
      stat(duration: 30, words: 40, time: 0.2),
      stat(duration: 50, words: 0, time: 9, failed: true),
    ])

    XCTAssertEqual(all.dictations, 2)
    XCTAssertEqual(all.words, 100)
    XCTAssertEqual(all.wordsPerDictation, 50)
    // 100 words at 40 a minute is 150 s of typing, against 60 s of speaking.
    XCTAssertEqual(all.timeSaved, 90)
    // Waits of 1.0 s (with clean-up) and 0.2 s.
    XCTAssertEqual(all.typicalWait ?? 0, 0.6, accuracy: 0.0001)
  }

  func testLengthBucketsUseTheirLowerEdge() {
    let all = summary([
      stat(duration: 4.9, words: 9), stat(duration: 5, words: 10), stat(duration: 80, words: 24),
      stat(duration: 200, words: 250),
    ])

    XCTAssertEqual(all.lengthByWords.map(\.count), [1, 2, 0, 0, 0, 1])
    XCTAssertEqual(all.lengthBySeconds.map(\.count), [1, 1, 0, 0, 0, 2])
    XCTAssertEqual(all.lengthByWords[1].share, 0.5)
    XCTAssertEqual(all.longestWords, 250)
    XCTAssertEqual(all.longestSeconds, 200)
  }

  // MARK: - Models

  func testAFallbackCountsTowardsTheModelThatWasChosen() {
    let mai = "microsoft/mai-transcribe-2"
    let all = summary([
      stat(used: mai, requested: mai, time: 1.5),
      stat(used: "whisper-large-v3-turbo", requested: mai, time: 6),
      stat(used: mai, requested: mai, time: 0, failed: true),
      stat(time: 0.3),
    ])

    XCTAssertEqual(all.transcriptionSpeed.map(\.model), ["whisper-large-v3-turbo", mai])
    XCTAssertEqual(all.transcriptionSpeed[1].count, 2)
    XCTAssertEqual(all.transcriptionSpeed[1].typical ?? 0, 3.75, accuracy: 0.0001)

    // Most trouble first.
    XCTAssertEqual(all.transcriptionTrouble.map(\.model), [mai, "whisper-large-v3-turbo"])
    let trouble = all.transcriptionTrouble[0]
    XCTAssertEqual([trouble.count, trouble.fellBack, trouble.failed], [3, 1, 1])
    XCTAssertEqual(trouble.fellBackRate, 1.0 / 3, accuracy: 0.0001)
    XCTAssertTrue(trouble.isEarlyEstimate)
  }

  func testDictationsFromBeforeFailuresWereRecordedStayOutOfTroubleRates() {
    let all = summary([
      stat(requested: nil), stat(requested: nil, cleanup: "openai/gpt-oss-20b"),
      stat(time: 0.3),
    ])

    XCTAssertEqual(all.transcriptionSpeed.first?.count, 3)
    XCTAssertEqual(all.transcriptionTrouble.first?.count, 1)
    XCTAssertTrue(all.cleanupTrouble.isEmpty)
    // Cleaned, but not timed.
    XCTAssertEqual(all.cleanupSpeed.first?.count, 1)
    XCTAssertEqual(all.cleanupSpeed.first?.timedCount, 0)
    XCTAssertNil(all.cleanupSpeed.first?.typical)
  }

  func testCleanUpFailuresAreCountedButNotTimed() {
    let gemini = "google/gemini-3.5-flash-lite"
    let all = summary([
      stat(cleanup: gemini, cleanupTime: 0.5), stat(cleanup: gemini, cleanupTime: 0.7),
      stat(cleanup: gemini, cleanupTime: 30, cleanupFailed: true),
    ])

    XCTAssertEqual(all.cleanupSpeed.first?.count, 2)
    XCTAssertEqual(all.cleanupSpeed.first?.typical ?? 0, 0.6, accuracy: 0.0001)
    XCTAssertEqual(all.cleanupTrouble.first?.count, 3)
    XCTAssertEqual(all.cleanupTrouble.first?.failed, 1)
    XCTAssertEqual(all.cleanupTrouble.first?.failedRate ?? 0, 1.0 / 3, accuracy: 0.0001)
  }

  func testOnlyFailuresIsNotEmpty() {
    XCTAssertTrue(summary([]).isEmpty)
    XCTAssertFalse(summary([stat(failed: true)]).isEmpty)
  }

  func testFailureRateAddsUpEveryModelAndLeavesOutUntrackedDictations() {
    let mai = "microsoft/mai-transcribe-2"
    let all = summary([
      stat(used: mai, requested: mai, failed: true),
      stat(used: "whisper-large-v3-turbo", requested: mai),
      stat(), stat(), stat(failed: true),
      // From before failures were recorded: counted as dictations, not in the rate.
      stat(requested: nil), stat(requested: nil),
    ])

    XCTAssertEqual(all.trackedDictations, 5)
    XCTAssertEqual(all.failedDictations, 2)
    XCTAssertEqual(all.failureRate ?? 0, 0.4, accuracy: 0.0001)
    XCTAssertNil(summary([stat(requested: nil)]).failureRate)
  }

  // MARK: - Names and formatting

  func testModelNamesComeFromTheCatalogues() {
    XCTAssertEqual(
      StatisticsModelName.transcription("microsoft/mai-transcribe-2"),
      StatisticsModelName(label: "MAI-Transcribe-2", provider: "OpenRouter"))
    XCTAssertEqual(
      StatisticsModelName.cleanup("openrouter/openai/gpt-oss-20b"),
      StatisticsModelName(label: "GPT OSS 20B", provider: "OpenRouter"))
    XCTAssertEqual(
      StatisticsModelName.transcription("retired-model"),
      StatisticsModelName(label: "retired-model", provider: nil))
  }

  func testFormatting() {
    XCTAssertEqual(StatisticsFormat.seconds(0.336), "0.34 s")
    XCTAssertEqual(StatisticsFormat.seconds(12.34), "12.3 s")
    XCTAssertEqual(StatisticsFormat.seconds(nil), "–")
    XCTAssertEqual(StatisticsFormat.percent(0), "0%")
    XCTAssertEqual(StatisticsFormat.percent(0.0004), "<0.1%")
    XCTAssertEqual(StatisticsFormat.percent(0.034), "3.4%")
    XCTAssertEqual(StatisticsFormat.share(0.004), "<1%")
    XCTAssertEqual(StatisticsFormat.share(0.414), "41%")
    XCTAssertEqual(StatisticsFormat.compact(9_999), "9,999")
    XCTAssertEqual(StatisticsFormat.compact(104_600), "105K")
    XCTAssertEqual(StatisticsFormat.duration(75_600), "21 h")
    XCTAssertEqual(StatisticsFormat.duration(5_400), "1 h 30 min")
    XCTAssertEqual(StatisticsFormat.niceCeiling(3.39), 4)
    XCTAssertEqual(StatisticsFormat.niceCeiling(0.061), 0.08, accuracy: 0.0001)
    XCTAssertEqual(StatisticsFormat.niceCeiling(0), 1)
  }

  // MARK: - Responsiveness

  private func timed(
    duration: TimeInterval = 5, micReady: Double? = 0.15, stopToPaste: Double? = 0.8,
    wireless: Bool? = false, reused: Bool? = true, path: TranscriptionPath? = .batch,
    cleanup: String? = nil, failed: Bool = false, used: String = "whisper-large-v3-turbo",
    requested: String? = "whisper-large-v3-turbo"
  ) -> DictationStat {
    var row = stat(
      duration: duration, used: used, requested: requested, failed: failed, cleanup: cleanup,
      cleanupTime: cleanup == nil ? nil : 0.3)
    row.micReadyLatency = micReady
    row.firstAudioLatency = micReady.map { $0 + 0.05 }
    row.stopToPasteLatency = stopToPaste
    row.inputWireless = wireless
    row.connectionReused = reused
    row.transcriptionPath = path
    return row
  }

  func testRowsFromBeforeLatencyWasMeasuredStayUnknown() {
    let figures = summary([stat(), stat()]).responsiveness
    XCTAssertTrue(figures.isEmpty)
    XCTAssertNil(figures.stopToPaste)
    XCTAssertEqual(figures.failures, 0)
  }

  func testStopToPasteGivesMedianAndP95WithItsCount() {
    let rows = (1...20).map { timed(stopToPaste: Double($0) / 10) } + [stat()]
    let figure = try! XCTUnwrap(summary(rows).responsiveness.stopToPaste)
    XCTAssertEqual(figure.count, 20)
    XCTAssertEqual(figure.median!, 1.05, accuracy: 0.0001)
    XCTAssertEqual(figure.p95!, 1.905, accuracy: 0.0001)
    XCTAssertTrue(figure.isEarlyEstimate)
  }

  func testMicReadyIsSplitByWiredAndWireless() {
    let rows = [
      timed(micReady: 0.1, wireless: false), timed(micReady: 0.12, wireless: false),
      timed(micReady: 0.6, wireless: true), timed(micReady: 0.2, wireless: nil),
    ]
    let micReady = summary(rows).responsiveness.micReady
    XCTAssertEqual(micReady.map(\.label), ["Wired", "Wireless"])
    XCTAssertEqual(micReady.map(\.count), [2, 1])
    XCTAssertEqual(micReady[1].median, 0.6)
  }

  func testFailuresAndUnpastedDictationsStayOutOfStopToPaste() {
    let rows = [
      timed(stopToPaste: 0.5),
      timed(stopToPaste: nil),  // notes, an agent or a failed paste
      timed(stopToPaste: nil, failed: true),
    ]
    let figures = summary(rows).responsiveness
    XCTAssertEqual(figures.stopToPaste?.count, 1)
    XCTAssertEqual(figures.failures, 1)
  }

  func testStopToPasteIsGroupedByLengthConnectionCleanupAndPath() {
    let rows = [
      timed(duration: 3, stopToPaste: 0.4, reused: true),
      timed(duration: 15, stopToPaste: 0.9, reused: false, cleanup: "gpt-oss-20b"),
      timed(duration: 45, stopToPaste: 1.6, reused: nil, path: .live),
      timed(duration: 5, stopToPaste: 2.0, path: .liveFallback),
    ]
    let figures = summary(rows).responsiveness
    XCTAssertEqual(
      figures.stopToPasteByLength.map(\.label), ["Under 10 s", "10–30 s", "30 s and over"])
    XCTAssertEqual(figures.stopToPasteByLength.map(\.count), [2, 1, 1])
    XCTAssertEqual(
      Set(figures.stopToPasteByConnection.map(\.label)), ["Reused connection", "New connection"])
    XCTAssertEqual(
      Set(figures.stopToPasteByCleanup.map(\.label)), ["No clean-up", "gpt-oss-20b"])
    XCTAssertEqual(Set(figures.stopToPasteByPath.map(\.label)), ["batch", "live", "live_fallback"])
    XCTAssertEqual(figures.liveAttempts, 2)
    XCTAssertEqual(figures.liveFallbacks, 1)
  }

  func testModelFallbacksAreCountedSeparately() {
    let rows = [
      timed(used: "whisper-large-v3-turbo", requested: "microsoft/mai-transcribe-2"),
      timed(),
    ]
    let figures = summary(rows).responsiveness
    XCTAssertEqual(figures.modelFallbacks, 1)
    XCTAssertEqual(figures.stopToPasteByModel.count, 1)
    XCTAssertEqual(figures.stopToPasteByModel.first?.count, 2)
  }
}
