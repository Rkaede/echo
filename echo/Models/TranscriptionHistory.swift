import Foundation

/// What a history row records. Only `dictation` rows are clean-ups of what was said, so
/// they are the ones prompt tuning learns from.
enum HistoryKind: String, Codable {
    /// Speech pasted as text, cleaned up or not.
    case dictation
    /// A spoken instruction (`transcribedText`) and the text Echo wrote for it.
    case compose
    /// A draft Echo wrote before anything was said. `transcribedText` holds any spoken steers.
    case draft
    /// A spoken task handed to an agent. Nothing was pasted.
    case agent
}

/// What happened to pasted text afterwards, as far as Echo could see (`EditObserver`).
enum EditOutcome: String, Codable {
    /// The text was still as pasted when the user moved on.
    case unedited
    /// The user changed it; `finalText` has what they ended up with.
    case edited
}

/// How many pasted texts Echo followed, and how many of them the user changed.
struct EditCounts: Equatable {
    var followed = 0
    var changed = 0
}

struct TranscriptionHistory: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let transcribedText: String
    let duration: TimeInterval
    let audioFileReference: String?
    let languageDetected: String?
    let modelUsed: String
    let wordCount: Int
    let applicationContext: String?
    let uploadTime: TimeInterval          // Legacy field: total time from upload start to completion (upload + server + download)
    let pureUploadTime: TimeInterval      // New: actual upload time only
    let downloadTime: TimeInterval        // New: response download time
    let totalNetworkTime: TimeInterval    // New: upload + download time
    let groqProcessingTime: TimeInterval
    let totalTranscriptionTime: TimeInterval
    let confidence: Double?
    let searchSnippet: String?
    let didFail: Bool                      // Whether the transcription failed
    let errorMessage: String?              // Error message if transcription failed
    let errorCategory: String?             // Error category if transcription failed
    let profileId: String?                 // Profile active when recorded (Echo 0.0.7 and later)
    let postProcessedText: String?         // Cleaned text that was pasted, when clean-up ran
    let postProcessingModel: String?       // Clean-up model that produced postProcessedText
    let requestedModel: String?            // Model the profile asked for; differs from modelUsed after a fallback (schema v9)
    let kind: HistoryKind                  // Dictation, written text, draft or agent task (schema v10)
    let finalText: String?                 // The pasted text after the user's edits, when Echo saw them
    let editOutcome: EditOutcome?          // nil when Echo could not watch the text field
    let screenContext: String?             // What was on screen, when the profile read it

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        transcribedText: String,
        duration: TimeInterval,
        audioFileReference: String? = nil,
        languageDetected: String? = nil,
        modelUsed: String,
        wordCount: Int? = nil,
        applicationContext: String? = nil,
        uploadTime: TimeInterval = 0,
        pureUploadTime: TimeInterval = 0,
        downloadTime: TimeInterval = 0,
        totalNetworkTime: TimeInterval = 0,
        groqProcessingTime: TimeInterval = 0,
        totalTranscriptionTime: TimeInterval = 0,
        confidence: Double? = nil,
        searchSnippet: String? = nil,
        didFail: Bool = false,
        errorMessage: String? = nil,
        errorCategory: String? = nil,
        profileId: String? = nil,
        postProcessedText: String? = nil,
        postProcessingModel: String? = nil,
        requestedModel: String? = nil,
        kind: HistoryKind = .dictation,
        finalText: String? = nil,
        editOutcome: EditOutcome? = nil,
        screenContext: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.transcribedText = transcribedText
        self.duration = duration
        self.audioFileReference = audioFileReference
        self.languageDetected = languageDetected
        self.modelUsed = modelUsed
        self.wordCount = wordCount ?? transcribedText.split(separator: " ").count
        self.applicationContext = applicationContext
        self.uploadTime = uploadTime
        self.pureUploadTime = pureUploadTime
        self.downloadTime = downloadTime
        self.totalNetworkTime = totalNetworkTime
        self.groqProcessingTime = groqProcessingTime
        self.totalTranscriptionTime = totalTranscriptionTime
        self.confidence = confidence
        self.searchSnippet = searchSnippet
        self.didFail = didFail
        self.errorMessage = errorMessage
        self.errorCategory = errorCategory
        self.profileId = profileId
        self.postProcessedText = postProcessedText
        self.postProcessingModel = postProcessingModel
        self.requestedModel = requestedModel
        self.kind = kind
        self.finalText = finalText
        self.editOutcome = editOutcome
        self.screenContext = screenContext
    }
}

extension TranscriptionHistory {
    /// The same dictation with a search snippet attached. Copies every field, so a search
    /// result is the whole row; when a field is added to the struct, add it here too.
    func withSearchSnippet(_ snippet: String) -> TranscriptionHistory {
        TranscriptionHistory(
            id: id,
            timestamp: timestamp,
            transcribedText: transcribedText,
            duration: duration,
            audioFileReference: audioFileReference,
            languageDetected: languageDetected,
            modelUsed: modelUsed,
            wordCount: wordCount,
            applicationContext: applicationContext,
            uploadTime: uploadTime,
            pureUploadTime: pureUploadTime,
            downloadTime: downloadTime,
            totalNetworkTime: totalNetworkTime,
            groqProcessingTime: groqProcessingTime,
            totalTranscriptionTime: totalTranscriptionTime,
            confidence: confidence,
            searchSnippet: snippet,
            didFail: didFail,
            errorMessage: errorMessage,
            errorCategory: errorCategory,
            profileId: profileId,
            postProcessedText: postProcessedText,
            postProcessingModel: postProcessingModel,
            requestedModel: requestedModel,
            kind: kind,
            finalText: finalText,
            editOutcome: editOutcome,
            screenContext: screenContext
        )
    }

    /// The text Echo inserted.
    var pastedText: String {
        postProcessedText ?? transcribedText
    }

    /// The text the user ended up with: their edited version when Echo saw one, otherwise
    /// what was pasted.
    var keptText: String {
        finalText ?? pastedText
    }

    // Shared because these are read from view bodies for every row on every render, and
    // building a formatter costs far more than using one.
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let relativeTimestampFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    var formattedTimestamp: String {
        Self.timestampFormatter.string(from: timestamp)
    }

    var relativeTimestamp: String {
        Self.relativeTimestampFormatter.localizedString(for: timestamp, relativeTo: Date())
    }
    
    var formattedDuration: String {
        let seconds = Int(duration)
        if seconds < 60 {
            return "\(seconds)s"
        } else {
            let minutes = seconds / 60
            let remainingSeconds = seconds % 60
            return "\(minutes)m \(remainingSeconds)s"
        }
    }
    
    /// The text a row is listed by: what was said, or what Echo wrote when the writing is
    /// the point of the row.
    var listText: String {
        switch kind {
        case .dictation, .agent: return transcribedText
        case .compose, .draft: return postProcessedText ?? transcribedText
        }
    }

    var truncatedText: String {
        let text = listText
        if text.count <= 50 {
            return text
        }
        return String(text.prefix(50)) + "..."
    }
    
    var displayText: AttributedString {
        if let snippet = searchSnippet {
            return snippet.htmlToAttributedString()
        } else {
            return AttributedString(truncatedText)
        }
    }
}

extension String {
    func htmlToAttributedString() -> AttributedString {
        let htmlString = self
            .replacingOccurrences(of: "<b>", with: "**")
            .replacingOccurrences(of: "</b>", with: "**")
        
        do {
            return try AttributedString(markdown: htmlString)
        } catch {
            // Fallback to plain text if markdown parsing fails
            return AttributedString(self.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
        }
    }
}