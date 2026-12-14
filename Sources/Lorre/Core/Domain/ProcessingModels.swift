import Foundation

struct NewSessionDraft: Sendable {
    var title: String
    var folderId: String?
    var status: SessionStatus
    var durationSeconds: Double?
    var recordingSource: RecordingSource
    var audioFileName: String
    var microphoneStemFileName: String?
    var systemAudioStemFileName: String?
    var recordedAt: Date?
}

struct RecordingFileLayout: Equatable, Sendable {
    var audioFileName: String
    var microphoneStemFileName: String?
    var systemAudioStemFileName: String?
}

struct RecordingRequest: Sendable {
    var source: RecordingSource
    var liveTranscriptionEnabled: Bool

    var sessionDirectory: URL?

    init(source: RecordingSource, liveTranscriptionEnabled: Bool = false, sessionDirectory: URL? = nil) {
        self.sessionDirectory = sessionDirectory
        self.source = source
        self.liveTranscriptionEnabled = liveTranscriptionEnabled
    }
}

struct RecordingCapture: Sendable {
    var startedAt: Date
    var endedAt: Date
    var durationSeconds: Double
}

struct RecorderLiveMonitorEvent: Equatable, Sendable {
    var meterLevel: Double?
    var preview: LiveTranscriptPreview?
}

struct LiveTranscriptPreview: Equatable, Sendable {
    var confirmedText: String
    var partialText: String
    var isFinalizing: Bool
    var errorMessage: String?
    var activeSpeakerID: String?
    var activeSpeakerDisplayName: String?
    var activeSpeakerConfidence: Double?
    var updatedAt: Date?

    init(
        confirmedText: String = "",
        partialText: String = "",
        isFinalizing: Bool = false,
        errorMessage: String? = nil,
        activeSpeakerID: String? = nil,
        activeSpeakerDisplayName: String? = nil,
        activeSpeakerConfidence: Double? = nil,
        updatedAt: Date? = nil
    ) {
        self.confirmedText = confirmedText
        self.partialText = partialText
        self.isFinalizing = isFinalizing
        self.errorMessage = errorMessage
        self.activeSpeakerID = activeSpeakerID
        self.activeSpeakerDisplayName = activeSpeakerDisplayName
        self.activeSpeakerConfidence = activeSpeakerConfidence
        self.updatedAt = updatedAt
    }

    var hasContent: Bool {
        !confirmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasSpeakerHint: Bool {
        !(activeSpeakerDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var combinedText: String {
        let confirmed = confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let partial = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        if confirmed.isEmpty { return partial }
        if partial.isEmpty { return confirmed }
        return "\(confirmed) \(partial)"
    }
}

struct TranscriptionTokenTiming: Equatable, Sendable {
    var startMs: Int
    var endMs: Int
    var text: String
    var confidence: Double?
}

struct TranscriptionUtterance: Equatable, Sendable {
    var startMs: Int
    var endMs: Int
    var text: String
    var confidence: Double?
    var tokenTimings: [TranscriptionTokenTiming]? = nil
}

struct TranscriptionResult: Equatable, Sendable {
    var engineName: String
    var utterances: [TranscriptionUtterance]
    var languageCode: String? = nil
    var alternatives: [TranscriptAlternative] = []
}

struct DiarizationSpan: Equatable, Sendable {
    var startMs: Int
    var endMs: Int
    var speakerId: String
    var sourceSpeakerId: String? = nil
}

struct DiarizationResult: Equatable, Sendable {
    var spans: [DiarizationSpan]
    var speakerProfiles: [SpeakerProfile] = []
}

enum DiarizationEngine: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case offlineVbx
    case sortformer
    case lsEend
    case nemotron3

    var shortLabel: String {
        switch self {
        case .offlineVbx:
            return "VBx"
        case .sortformer:
            return "Sort"
        case .lsEend:
            return "LS-EEND"
        case .nemotron3:
            return "Nemotron"
        }
    }

    var detailLabel: String {
        switch self {
        case .offlineVbx:
            return "Offline VBx"
        case .sortformer:
            return "Sortformer"
        case .lsEend:
            return "LS-EEND"
        case .nemotron3:
            return "Nemotron 3"
        }
    }

    var settingsSummary: String {
        switch self {
        case .offlineVbx:
            return "Best offline-quality clustering across a full recording."
        case .sortformer:
            return "Stable 4-speaker diarization with stronger identity continuity."
        case .lsEend:
            return "Overlap-friendly diarization for up to 10 speakers."
        case .nemotron3:
            return "Neural Engine streaming diarizer for up to 8 speakers."
        }
    }
}

struct DiarizationSpeakerCountHint: Codable, Equatable, Hashable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case auto
        case exact
        case range
    }

    var mode: Mode
    var exactCount: Int?
    var minCount: Int?
    var maxCount: Int?

    static let auto = DiarizationSpeakerCountHint(mode: .auto, exactCount: nil, minCount: nil, maxCount: nil)

    static var tuningPresets: [DiarizationSpeakerCountHint] {
        [
            .auto,
            .exact(1),
            .exact(2),
            .exact(3),
            .exact(4),
            .range(min: 2, max: 4),
            .range(min: 2, max: 6)
        ]
    }

    static func exact(_ count: Int) -> DiarizationSpeakerCountHint {
        DiarizationSpeakerCountHint(mode: .exact, exactCount: count, minCount: nil, maxCount: nil).normalized()
    }

    static func range(min: Int, max: Int) -> DiarizationSpeakerCountHint {
        DiarizationSpeakerCountHint(mode: .range, exactCount: nil, minCount: min, maxCount: max).normalized()
    }

    func normalized() -> DiarizationSpeakerCountHint {
        let clamp: (Int?) -> Int? = { value in
            guard let value else { return nil }
            return min(20, max(1, value))
        }

        switch mode {
        case .auto:
            return .auto
        case .exact:
            guard let exact = clamp(exactCount) else { return .auto }
            return DiarizationSpeakerCountHint(mode: .exact, exactCount: exact, minCount: nil, maxCount: nil)
        case .range:
            let minValue = clamp(minCount)
            let maxValue = clamp(maxCount)
            guard var lower = minValue ?? maxValue, var upper = maxValue ?? minValue else {
                return .auto
            }
            if lower > upper { swap(&lower, &upper) }
            return DiarizationSpeakerCountHint(mode: .range, exactCount: nil, minCount: lower, maxCount: upper)
        }
    }

    var shortLabel: String {
        let value = normalized()
        switch value.mode {
        case .auto:
            return "Auto"
        case .exact:
            return "=\(value.exactCount ?? 0)"
        case .range:
            return "\(value.minCount ?? 0)-\(value.maxCount ?? 0)"
        }
    }

    var detailLabel: String {
        let value = normalized()
        switch value.mode {
        case .auto:
            return "Auto"
        case .exact:
            return "Exact \(value.exactCount ?? 0)"
        case .range:
            return "Range \(value.minCount ?? 0)-\(value.maxCount ?? 0)"
        }
    }
}

struct ProcessingUpdate: Sendable {
    var phase: ProcessingPhase
    var component: ProcessingComponent?
    var label: String
    var detail: String?
    var fraction: Double?

    init(
        phase: ProcessingPhase,
        component: ProcessingComponent? = nil,
        label: String,
        detail: String? = nil,
        fraction: Double? = nil
    ) {
        self.phase = phase
        self.component = component
        self.label = label
        self.detail = detail
        self.fraction = fraction
    }
}

struct ModelPreparationSnapshot: Codable, Equatable, Sendable {
    var preparedAt: Date
    var runtimeStatusSummary: String
    var componentVersionsSummary: String
}

struct VocabularyBoostingConfiguration: Codable, Equatable, Sendable {
    var isEnabled: Bool
    var simpleFormatTerms: String

    init(
        isEnabled: Bool = false,
        simpleFormatTerms: String = ""
    ) {
        self.isEnabled = isEnabled
        self.simpleFormatTerms = simpleFormatTerms
    }

    var simpleFormatEntries: [VocabularyBoostingEntry] {
        simpleFormatTerms
            .split(whereSeparator: { $0.isNewline })
            .compactMap { VocabularyBoostingEntry(simpleFormatLine: String($0)) }
    }

    var runtimeSimpleFormatTerms: String {
        simpleFormatEntries
            .map(\.simpleFormatLine)
            .joined(separator: "\n")
    }
}

struct VocabularyBoostingEntry: Equatable, Sendable {
    var term: String
    var aliases: [String]

    init(term: String, aliases: [String] = []) {
        self.term = term
        self.aliases = aliases
    }

    init?(simpleFormatLine: String) {
        let trimmed = simpleFormatLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }

        if let colonIndex = trimmed.firstIndex(of: ":") {
            let rawTerm = String(trimmed[..<colonIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawTerm.isEmpty else { return nil }
            let rawAliases = String(trimmed[trimmed.index(after: colonIndex)...])
            self.term = rawTerm
            self.aliases = rawAliases
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } else {
            self.term = trimmed
            self.aliases = []
        }
    }

    var simpleFormatLine: String {
        if aliases.isEmpty {
            return term
        }
        return "\(term): \(aliases.joined(separator: ", "))"
    }
}

