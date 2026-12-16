import SwiftUI

/// Settings › Assistant › Corrections: each text Echo inserted that the user then changed, with
/// the changed words marked.
struct CorrectionsView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var corrections: [Correction]?

  private static let limit = 200

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(corrections ?? []) { correction in
            CorrectionRow(correction: correction) {
              dismiss()
              MainWindowModel.shared.showHistory(selecting: correction.id)
            }
          }
        }
        .padding(12)
      }
      .overlay {
        if corrections?.isEmpty == true {
          Text("No corrections").foregroundColor(.secondary)
        }
      }

      HStack {
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(width: 600, height: 480)
    .task {
      let rows = await HistoryManager.shared.corrections(limit: Self.limit)
      corrections = await Task.detached { rows.map(Correction.init) }.value
    }
  }
}

/// One corrected text, with its differences worked out.
private struct Correction: Identifiable {
  let id: UUID
  let caption: String
  let diff: AttributedString

  init(_ row: TranscriptionHistory) {
    id = row.id
    let date = row.timestamp.formatted(date: .abbreviated, time: .shortened)
    caption = [date, row.applicationContext].compactMap { $0 }.joined(separator: " · ")
    diff = WordDiff.parts(old: row.pastedText, new: row.keptText)
      .map(Self.styled)
      .reduce(AttributedString(), +)
  }

  private static func styled(_ part: WordDiff.Part) -> AttributedString {
    var text = AttributedString(part.text)
    // The space before a word is part of its text but should not be marked.
    let word = text.characters.firstIndex { !$0.isWhitespace } ?? text.startIndex
    switch part.change {
    case .same: break
    case .skipped: text.foregroundColor = .secondary
    case .removed:
      text.foregroundColor = .secondary
      text[word...].strikethroughStyle = .single
    case .added:
      text[word...].backgroundColor = .green.opacity(0.25)
    }
    return text
  }
}

private struct CorrectionRow: View {
  let correction: Correction
  let onOpen: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: onOpen) {
      VStack(alignment: .leading, spacing: 4) {
        Text(correction.caption)
          .font(.caption)
          .foregroundColor(.secondary)
        Text(correction.diff)
          .lineSpacing(2)
          .multilineTextAlignment(.leading)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(
        RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(isHovered ? 0.06 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help("Show in History")
  }
}
