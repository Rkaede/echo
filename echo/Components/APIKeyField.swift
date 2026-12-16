import SwiftUI

/// A key field with a small button that asks the service whether the key works, and a link to
/// where keys come from. The answer shows in the button, with the reason on the link's line
/// when there is one, so nothing moves.
struct APIKeyField: View {
  let service: APIKeyService
  @Binding var key: String
  /// Address without its scheme, which is also how the link reads.
  let keyPage: String

  @State private var result: APIKeyChecker.Result?
  @State private var check: Task<Void, Never>?

  var body: some View {
    LabeledContent("API Key") {
      HStack(spacing: 8) {
        SecureField("API Key", text: $key)
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 360)
        checkButton
      }
    }
    .onChange(of: key) { reset() }
    .onDisappear { reset() }

    HStack(spacing: 12) {
      Link("Get a key at \(keyPage)", destination: URL(string: "https://\(keyPage)")!)
      Spacer(minLength: 0)
      if let problem {
        Text(problem).foregroundColor(.secondary)
      }
    }
    .font(.caption)
  }

  private var checkButton: some View {
    Button(action: startCheck) {
      ZStack {
        Image(systemName: icon.name)
          .font(.system(size: 14))
          .foregroundStyle(icon.color)
          .opacity(check == nil ? 1 : 0)
        ProgressView()
          .controlSize(.small)
          .opacity(check == nil ? 0 : 1)
      }
      .frame(width: 24, height: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(key.isEmpty || check != nil)
    .opacity(key.isEmpty ? 0.4 : 1)
    .help(helpText)
    .accessibilityLabel(helpText)
  }

  private var icon: (name: String, color: Color) {
    switch result {
    case nil: return ("checkmark.circle", .secondary)
    case .valid: return ("checkmark.circle.fill", .green)
    case .rejected: return ("xmark.circle.fill", .red)
    case .unknown: return ("exclamationmark.triangle.fill", .orange)
    }
  }

  private var helpText: String {
    if let problem { return problem }
    return result == .valid
      ? "\(service.displayName) accepts this key" : "Check this \(service.displayName) key"
  }

  private var problem: String? {
    switch result {
    case .rejected(let reason), .unknown(let reason): return reason
    case .valid, nil: return nil
    }
  }

  private func startCheck() {
    result = nil
    check = Task {
      let answer = await APIKeyChecker.check(key, for: service)
      // The key changed while it was being checked: the answer is about the old one.
      guard !Task.isCancelled else { return }
      result = answer
      check = nil
    }
  }

  private func reset() {
    check?.cancel()
    check = nil
    result = nil
  }
}
