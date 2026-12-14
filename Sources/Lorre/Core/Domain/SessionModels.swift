import Foundation

enum SessionStatus: String, Codable, CaseIterable, Sendable {
    case idle
    case recording
    case processing
    case ready
    case error

    var label: String {
        switch self {
        case .idle: "Idle"
        case .recording: "Recording"
        case .processing: "Processing"
        case .ready: "Ready"
        case .error: "Error"
        }
    }
}

enum ProcessingPhase: String, Codable, CaseIterable, Sendable {
    case preparing
    case transcribing
    case diarizing
    case assembling
    case saving

    var label: String {
        switch self {
        case .preparing: "Preparing models"
        case .transcribing: "Transcribing audio"
        case .diarizing: "Assigning speakers"
        case .assembling: "Assembling transcript"
        case .saving: "Saving transcript"
        }
    }
}

enum ProcessingComponent: String, Codable, CaseIterable, Sendable {
    case registry
    case asr
    case vad
    case diarization
    case livePreview
    case speakerEnrollment

    var label: String {
        switch self {
        case .registry: "Registry"
        case .asr: "ASR"
        case .vad: "VAD"
        case .diarization: "Diarization"
        case .livePreview: "Live Preview"
        case .speakerEnrollment: "Speaker Enrollment"
        }
    }
}

enum ExportFormat: String, Codable, CaseIterable, Sendable {
    case markdown
    case plainText
    case json

    var fileExtension: String {
        switch self {
        case .markdown: "md"
        case .plainText: "txt"
        case .json: "json"
        }
    }

    var label: String {
        switch self {
        case .markdown: "Markdown"
        case .plainText: "Plain Text"
        case .json: "JSON"
        }
    }
}

enum RecordingSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case microphone
    case systemAudio
    case microphoneAndSystemAudio

    var id: String { rawValue }

    var label: String {
        switch self {
        case .microphone: "Microphone"
        case .systemAudio: "System audio"
        case .microphoneAndSystemAudio: "Microphone + system audio"
        }
    }

    var shortLabel: String {
        switch self {
        case .microphone: "Mic"
        case .systemAudio: "System"
        case .microphoneAndSystemAudio: "Mic + Sys"
        }
    }

    var includesMicrophone: Bool {
        switch self {
        case .microphone, .microphoneAndSystemAudio:
            true
        case .systemAudio:
            false
        }
    }

    var includesSystemAudio: Bool {
        switch self {
        case .systemAudio, .microphoneAndSystemAudio:
            true
        case .microphone:
            false
        }
    }
}

enum SpeakerBadgeVariant: String, Codable, CaseIterable, Sendable {
    case filled
    case outline
    case doubleOutline
    case dashed
}

struct SessionDirtyFlags: Codable, Equatable, Sendable {
    var titleEdited: Bool = false
    var transcriptEdited: Bool = false
    var speakerEdited: Bool = false

    static let clean = SessionDirtyFlags()

    var hasChanges: Bool {
        titleEdited || transcriptEdited || speakerEdited
    }
}

struct ProcessingSummary: Codable, Equatable, Sendable {
    var queuedAt: Date?
    var startedAt: Date?
    var completedAt: Date?
    var progressPhase: ProcessingPhase?
    var progressLabel: String?
    var progressFraction: Double?

    static let none = ProcessingSummary(
        queuedAt: nil,
        startedAt: nil,
        completedAt: nil,
        progressPhase: nil,
        progressLabel: nil,
        progressFraction: nil
    )
}

struct ExportRecord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var format: ExportFormat
    var fileName: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        format: ExportFormat,
        fileName: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.format = format
        self.fileName = fileName
        self.createdAt = createdAt
    }
}

struct SessionManifest: Identifiable, Codable, Equatable, Sendable {
    var schemaVersion: Int
    var id: UUID
    var title: String
    var folderId: String?
    var status: SessionStatus
    var createdAt: Date
    var updatedAt: Date
    var recordedAt: Date?
    var durationSeconds: Double?
    var notes: String?
    var recordingSource: RecordingSource
    var audioFileName: String
    var audioDeletedAt: Date?
    var microphoneStemFileName: String?
    var systemAudioStemFileName: String?
    var transcriptFileName: String?
    var exports: [ExportRecord]
    var processing: ProcessingSummary
    var lastErrorMessage: String?
    var dirtyFlags: SessionDirtyFlags

    init(
        schemaVersion: Int = 1,
        id: UUID = UUID(),
        title: String,
        folderId: String? = nil,
        status: SessionStatus,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        recordedAt: Date? = nil,
        durationSeconds: Double? = nil,
        notes: String? = nil,
        recordingSource: RecordingSource = .microphone,
        audioFileName: String,
        audioDeletedAt: Date? = nil,
        microphoneStemFileName: String? = nil,
        systemAudioStemFileName: String? = nil,
        transcriptFileName: String? = nil,
        exports: [ExportRecord] = [],
        processing: ProcessingSummary = .none,
        lastErrorMessage: String? = nil,
        dirtyFlags: SessionDirtyFlags = .clean
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.folderId = folderId
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.recordedAt = recordedAt
        self.durationSeconds = durationSeconds
        self.notes = notes
        self.recordingSource = recordingSource
        self.audioFileName = audioFileName
        self.audioDeletedAt = audioDeletedAt
        self.microphoneStemFileName = microphoneStemFileName
        self.systemAudioStemFileName = systemAudioStemFileName
        self.transcriptFileName = transcriptFileName
        self.exports = exports
        self.processing = processing
        self.lastErrorMessage = lastErrorMessage
        self.dirtyFlags = dirtyFlags
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled Session" : trimmed
    }

    var normalizedNotes: String {
        notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var hasRetainedAudio: Bool {
        audioDeletedAt == nil && !audioFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case title
        case folderId
        case status
        case createdAt
        case updatedAt
        case recordedAt
        case durationSeconds
        case notes
        case recordingSource
        case audioFileName
        case audioDeletedAt
        case microphoneStemFileName
        case systemAudioStemFileName
        case transcriptFileName
        case exports
        case processing
        case lastErrorMessage
        case dirtyFlags
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.id = try container.decode(UUID.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.folderId = try container.decodeIfPresent(String.self, forKey: .folderId)
        self.status = try container.decode(SessionStatus.self, forKey: .status)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        self.recordedAt = try container.decodeIfPresent(Date.self, forKey: .recordedAt)
        self.durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes)
        self.recordingSource = try container.decodeIfPresent(RecordingSource.self, forKey: .recordingSource) ?? .microphone
        self.audioFileName = try container.decode(String.self, forKey: .audioFileName)
        self.audioDeletedAt = try container.decodeIfPresent(Date.self, forKey: .audioDeletedAt)
        self.microphoneStemFileName = try container.decodeIfPresent(String.self, forKey: .microphoneStemFileName)
        self.systemAudioStemFileName = try container.decodeIfPresent(String.self, forKey: .systemAudioStemFileName)
        self.transcriptFileName = try container.decodeIfPresent(String.self, forKey: .transcriptFileName)
        self.exports = try container.decodeIfPresent([ExportRecord].self, forKey: .exports) ?? []
        self.processing = try container.decodeIfPresent(ProcessingSummary.self, forKey: .processing) ?? .none
        self.lastErrorMessage = try container.decodeIfPresent(String.self, forKey: .lastErrorMessage)
        self.dirtyFlags = try container.decodeIfPresent(SessionDirtyFlags.self, forKey: .dirtyFlags) ?? .clean
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(folderId, forKey: .folderId)
        try container.encode(status, forKey: .status)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(recordedAt, forKey: .recordedAt)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(notes, forKey: .notes)
        try container.encode(recordingSource, forKey: .recordingSource)
        try container.encode(audioFileName, forKey: .audioFileName)
        try container.encodeIfPresent(audioDeletedAt, forKey: .audioDeletedAt)
        try container.encodeIfPresent(microphoneStemFileName, forKey: .microphoneStemFileName)
        try container.encodeIfPresent(systemAudioStemFileName, forKey: .systemAudioStemFileName)
        try container.encodeIfPresent(transcriptFileName, forKey: .transcriptFileName)
        try container.encode(exports, forKey: .exports)
        try container.encode(processing, forKey: .processing)
        try container.encodeIfPresent(lastErrorMessage, forKey: .lastErrorMessage)
        try container.encode(dirtyFlags, forKey: .dirtyFlags)
    }
}

