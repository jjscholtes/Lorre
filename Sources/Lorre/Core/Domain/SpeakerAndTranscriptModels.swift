import Foundation

struct SpeakerProfile: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var displayName: String
    var styleVariant: SpeakerBadgeVariant
    var isUserRenamed: Bool

    var isKnownSpeaker: Bool {
        id.uppercased().hasPrefix("K")
    }

    var safeDisplayName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return id == "UNK" ? "Unknown speaker" : "Unassigned"
        }
        return trimmed
    }

    static func defaultProfile(id: String) -> SpeakerProfile {
        let variant: SpeakerBadgeVariant
        switch id {
        case "S1": variant = .filled
        case "S2": variant = .outline
        case "S3": variant = .doubleOutline
        default: variant = .dashed
        }
        return SpeakerProfile(
            id: id,
            displayName: id == "UNK" ? "Unknown speaker" : "Speaker \(id)",
            styleVariant: variant,
            isUserRenamed: false
        )
    }
}

struct KnownSpeakerReferenceClip: Codable, Equatable, Sendable {
    var sourceFileName: String
    var storedFileName: String
    var durationSeconds: Double
    var sampleRate: Int
    var importedAt: Date
}

struct KnownSpeakerEnrollmentData: Equatable, Sendable {
    var embedding: [Float]
    var durationSeconds: Double
    var sampleRate: Int
}

struct KnownSpeaker: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var displayName: String
    var embedding: [Float]
    var styleVariant: SpeakerBadgeVariant
    var createdAt: Date
    var updatedAt: Date
    var enrollmentCount: Int
    var referenceClip: KnownSpeakerReferenceClip?

    init(
        id: String,
        displayName: String,
        embedding: [Float],
        styleVariant: SpeakerBadgeVariant,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        enrollmentCount: Int = 1,
        referenceClip: KnownSpeakerReferenceClip? = nil
    ) {
        self.id = id
        self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.embedding = embedding
        self.styleVariant = styleVariant
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.enrollmentCount = max(1, enrollmentCount)
        self.referenceClip = referenceClip
    }

    var safeDisplayName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    var speakerProfile: SpeakerProfile {
        SpeakerProfile(
            id: id,
            displayName: safeDisplayName,
            styleVariant: styleVariant,
            isUserRenamed: true
        )
    }
}

struct ModelRegistryConfiguration: Codable, Equatable, Sendable {
    static let defaultBaseURL = "https://huggingface.co"

    var customBaseURL: String?

    init(customBaseURL: String? = nil) {
        self.customBaseURL = Self.normalize(customBaseURL)
    }

    var normalizedBaseURL: String? {
        Self.normalize(customBaseURL)
    }

    var isDefault: Bool {
        normalizedBaseURL == nil
    }

    var summaryLabel: String {
        normalizedBaseURL ?? Self.defaultBaseURL
    }

    func validatedForModelDownloads() throws -> ModelRegistryConfiguration {
        guard let normalizedBaseURL else { return self }
        guard let url = URL(string: normalizedBaseURL),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LorreError.persistenceFailed("Enter a full HTTPS registry base URL, for example \(Self.defaultBaseURL).")
        }
        return self
    }

    static func normalize(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var normalized = trimmed
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized.isEmpty ? nil : normalized
    }
}

struct TranscriptSegment: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var startMs: Int
    var endMs: Int
    var text: String
    var speakerId: String?
    var sourceSpeakerId: String?
    var confidence: Double?
    var isEdited: Bool
    var lastEditedAt: Date?

    init(
        id: UUID = UUID(),
        startMs: Int,
        endMs: Int,
        text: String,
        speakerId: String?,
        sourceSpeakerId: String? = nil,
        confidence: Double? = nil,
        isEdited: Bool = false,
        lastEditedAt: Date? = nil
    ) {
        self.id = id
        self.startMs = max(0, startMs)
        self.endMs = max(self.startMs, endMs)
        self.text = text
        self.speakerId = speakerId
        self.sourceSpeakerId = sourceSpeakerId
        self.confidence = confidence
        self.isEdited = isEdited
        self.lastEditedAt = lastEditedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case startMs
        case endMs
        case text
        case speakerId
        case sourceSpeakerId
        case confidence
        case isEdited
        case lastEditedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            startMs: try container.decode(Int.self, forKey: .startMs),
            endMs: try container.decode(Int.self, forKey: .endMs),
            text: try container.decode(String.self, forKey: .text),
            speakerId: try container.decodeIfPresent(String.self, forKey: .speakerId),
            sourceSpeakerId: try container.decodeIfPresent(String.self, forKey: .sourceSpeakerId),
            confidence: try container.decodeIfPresent(Double.self, forKey: .confidence),
            isEdited: try container.decodeIfPresent(Bool.self, forKey: .isEdited) ?? false,
            lastEditedAt: try container.decodeIfPresent(Date.self, forKey: .lastEditedAt)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(startMs, forKey: .startMs)
        try container.encode(endMs, forKey: .endMs)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(speakerId, forKey: .speakerId)
        try container.encodeIfPresent(sourceSpeakerId, forKey: .sourceSpeakerId)
        try container.encodeIfPresent(confidence, forKey: .confidence)
        try container.encode(isEdited, forKey: .isEdited)
        try container.encodeIfPresent(lastEditedAt, forKey: .lastEditedAt)
    }
}

struct TranscriptDocument: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var sessionId: UUID
    var languageHint: String?
    var sourceEngine: String
    var segments: [TranscriptSegment]
    var speakers: [SpeakerProfile]
    var alternatives: [TranscriptAlternative]
    var createdAt: Date
    var updatedAt: Date

    init(
        schemaVersion: Int = 1,
        sessionId: UUID,
        languageHint: String? = "en",
        sourceEngine: String,
        segments: [TranscriptSegment],
        speakers: [SpeakerProfile],
        alternatives: [TranscriptAlternative] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.sessionId = sessionId
        self.languageHint = languageHint
        self.sourceEngine = sourceEngine
        self.segments = segments
        self.speakers = speakers
        self.alternatives = alternatives
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case sessionId
        case languageHint
        case sourceEngine
        case segments
        case speakers
        case alternatives
        case createdAt
        case updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.sessionId = try container.decode(UUID.self, forKey: .sessionId)
        self.languageHint = try container.decodeIfPresent(String.self, forKey: .languageHint) ?? "en"
        self.sourceEngine = try container.decode(String.self, forKey: .sourceEngine)
        self.segments = try container.decode([TranscriptSegment].self, forKey: .segments)
        self.speakers = try container.decode([SpeakerProfile].self, forKey: .speakers)
        self.alternatives = try container.decodeIfPresent([TranscriptAlternative].self, forKey: .alternatives) ?? []
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(sessionId, forKey: .sessionId)
        try container.encodeIfPresent(languageHint, forKey: .languageHint)
        try container.encode(sourceEngine, forKey: .sourceEngine)
        try container.encode(segments, forKey: .segments)
        try container.encode(speakers, forKey: .speakers)
        try container.encode(alternatives, forKey: .alternatives)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    func speaker(for id: String?) -> SpeakerProfile {
        guard let id else {
            return speakers.first(where: { $0.id == "UNK" }) ?? .defaultProfile(id: "UNK")
        }
        return speakers.first(where: { $0.id == id }) ?? .defaultProfile(id: id)
    }
}

struct TranscriptAlternative: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var engineName: String
    var languageCode: String
    var text: String
    var createdAt: Date
    var processingSeconds: Double

    init(
        id: UUID = UUID(),
        engineName: String,
        languageCode: String,
        text: String,
        createdAt: Date = Date(),
        processingSeconds: Double
    ) {
        self.id = id
        self.engineName = engineName
        self.languageCode = languageCode
        self.text = text
        self.createdAt = createdAt
        self.processingSeconds = processingSeconds
    }
}

