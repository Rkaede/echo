import Foundation

/// What Echo's requests cost over one range, worked out from `APICost` rows.
struct CostSummary: Equatable {
  /// One kind of spending in one day or week.
  struct Bucket: Equatable, Identifiable {
    let start: Date
    let group: CostGroup
    let cost: Double
    var id: String { "\(start.timeIntervalSince1970)-\(group.rawValue)" }
  }

  /// One line of a cost table.
  struct Line<Key: Equatable>: Equatable {
    let key: Key
    let requests: Int
    let cost: Double
    var perThousand: Double { requests > 0 ? cost / Double(requests) * 1_000 : 0 }
  }

  struct Model: Hashable {
    let name: String
    let provider: String
  }

  let total: Double
  let requests: Int
  /// The average dictation, a thousand times over: transcription and clean-up only, so a few
  /// agent tasks do not change it. Nil without dictations.
  let perThousandDictations: Double?
  /// Days or weeks with spending, matching the activity chart's columns.
  let buckets: [Bucket]
  /// Every column, spending or not.
  let columns: [Date]
  let isWeekly: Bool
  /// Dearest first.
  let byModel: [Line<Model>]
  let byPurpose: [Line<CostPurpose>]
  /// Whether any figure was estimated from a dictation made before costs were recorded.
  let includesEstimates: Bool

  /// The kinds of spending in the range, in their fixed order.
  var groups: [CostGroup] {
    let present = Set(buckets.map(\.group))
    return CostGroup.allCases.filter(present.contains)
  }

  /// - Parameters:
  ///   - costs: the range's costs, in any order.
  ///   - columns: the start of each day or week shown, oldest first.
  static func make(costs: [APICost], dictations: Int, columns: [Date], isWeekly: Bool) -> CostSummary {
    var spent: [Date: [CostGroup: Double]] = [:]
    for cost in costs {
      // A draft can come before the first dictation; it goes in the first column.
      guard let column = columns.last(where: { $0 <= cost.timestamp }) ?? columns.first else { break }
      spent[column, default: [:]][cost.purpose.group, default: 0] += cost.cost
    }

    func lines<Key: Hashable>(_ key: (APICost) -> Key, name: (Key) -> String) -> [Line<Key>] {
      Dictionary(grouping: costs, by: key)
        .map { Line(key: $0, requests: $1.count, cost: $1.reduce(0) { $0 + $1.cost }) }
        .sorted { ($1.cost, name($0.key)) < ($0.cost, name($1.key)) }
    }

    let dictating = costs.filter { $0.purpose == .transcription || $0.purpose == .cleanup }
      .reduce(0) { $0 + $1.cost }
    return CostSummary(
      total: costs.reduce(0) { $0 + $1.cost },
      requests: costs.count,
      perThousandDictations: dictations > 0 ? dictating / Double(dictations) * 1_000 : nil,
      buckets: columns.flatMap { column in
        CostGroup.allCases.compactMap { group in
          spent[column]?[group].map { Bucket(start: column, group: group, cost: $0) }
        }
      },
      columns: columns,
      isWeekly: isWeekly,
      byModel: lines({ Model(name: $0.model, provider: $0.provider) }, name: \.name),
      byPurpose: lines(\.purpose, name: \.rawValue),
      includesEstimates: costs.contains { $0.source == .estimated })
  }
}

extension StatisticsModelName {
  /// A model by the name its requests carry, which for clean-up and the assistant is the
  /// provider's own name rather than the one Echo's settings store.
  static func cost(_ model: CostSummary.Model) -> StatisticsModelName {
    let provider = APIProvider(rawValue: model.provider)
    let label =
      TranscriptionData.option(for: model.name)?.label
      ?? PostProcessingModelOption.allOptions
      .first { $0.apiModel == model.name && $0.provider == provider }?.label
      ?? AssistantModelOption.routes.first { $0.apiModel == model.name }?.label
      ?? LiveTranscriptionModel.allCases
      .first { [$0.openRouterModelID, "elevenlabs/\($0.elevenLabsModelID)"].contains(model.name) }?
      .label
      ?? (model.name == LiveTranscriptionConfig.nativeEditingModelID ? "Transcript editing" : model.name)
    return StatisticsModelName(
      label: label,
      provider: provider?.displayName
        ?? (model.provider == APICost.elevenLabs ? LiveTranscriptionRoute.elevenLabs.label : nil))
  }
}
