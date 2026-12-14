import Foundation

enum BatchTranscriptionMode: String, Codable, CaseIterable, Equatable, Sendable {
    case parakeetV2English
    case parakeetV3
    case parakeetUltra
    case parakeetV3WithCohereQualityPass

    var label: String {
        switch self {
        case .parakeetV2English:
            return "Parakeet v2 English"
        case .parakeetV3:
            return "Parakeet v3 multilingual"
        case .parakeetUltra:
            return "Parakeet Ultra multilingual"
        case .parakeetV3WithCohereQualityPass:
            return "Parakeet + Cohere"
        }
    }

    var settingsSummary: String {
        switch self {
        case .parakeetV2English:
            return "English-only Parakeet path with tighter vocabulary recall."
        case .parakeetV3:
            return "Default timed transcript path with token timings and speaker alignment."
        case .parakeetUltra:
            return "Higher-accuracy v3 successor for the same languages; one-time ~630 MB download."
        case .parakeetV3WithCohereQualityPass:
            return "Adds a lazy Cohere alternate draft; timed rows still use Parakeet."
        }
    }

    var isEnglishOnly: Bool {
        switch self {
        case .parakeetV2English:
            return true
        case .parakeetV3, .parakeetUltra, .parakeetV3WithCohereQualityPass:
            return false
        }
    }
}

enum CohereTranscriptMode: String, Codable, CaseIterable, Equatable, Sendable {
    case verbatim
    case clean

    var label: String {
        switch self {
        case .verbatim:
            return "Verbatim"
        case .clean:
            return "Clean"
        }
    }

    var summary: String {
        switch self {
        case .verbatim:
            return "Keeps spoken fillers, false starts, and repetitions."
        case .clean:
            return "Drops fillers and repetitions for a cleaner readable draft."
        }
    }
}

struct BatchTranscriptionConfiguration: Codable, Equatable, Sendable {
    static let supportedLanguageCodes = ["en", "fr", "de", "es", "it", "pt", "nl", "pl"]

    var mode: BatchTranscriptionMode
    var languageCode: String
    var parallelChunkConcurrency: Int
    var cohereTranscriptMode: CohereTranscriptMode

    init(
        mode: BatchTranscriptionMode = .parakeetV3,
        languageCode: String = "en",
        parallelChunkConcurrency: Int = 4,
        cohereTranscriptMode: CohereTranscriptMode = .verbatim
    ) {
        let normalizedLanguageCode = Self.normalizedLanguageCode(languageCode)
        self.mode = Self.normalizedMode(mode, languageCode: normalizedLanguageCode)
        self.languageCode = normalizedLanguageCode
        self.parallelChunkConcurrency = Self.normalizedConcurrency(parallelChunkConcurrency)
        self.cohereTranscriptMode = cohereTranscriptMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try container.decodeIfPresent(BatchTranscriptionMode.self, forKey: .mode) ?? .parakeetV3
        let languageCode = try container.decodeIfPresent(String.self, forKey: .languageCode) ?? "en"
        let parallelChunkConcurrency = try container.decodeIfPresent(Int.self, forKey: .parallelChunkConcurrency) ?? 4
        let cohereTranscriptMode = try container.decodeIfPresent(CohereTranscriptMode.self, forKey: .cohereTranscriptMode) ?? .verbatim
        self.init(
            mode: mode,
            languageCode: languageCode,
            parallelChunkConcurrency: parallelChunkConcurrency,
            cohereTranscriptMode: cohereTranscriptMode
        )
    }

    var normalized: BatchTranscriptionConfiguration {
        BatchTranscriptionConfiguration(
            mode: mode,
            languageCode: languageCode,
            parallelChunkConcurrency: parallelChunkConcurrency,
            cohereTranscriptMode: cohereTranscriptMode
        )
    }

    static func normalizedLanguageCode(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "en" : trimmed
    }

    static func availableModes(forLanguageCode languageCode: String) -> [BatchTranscriptionMode] {
        let normalizedLanguageCode = normalizedLanguageCode(languageCode)
        return BatchTranscriptionMode.allCases.filter { mode in
            !mode.isEnglishOnly || normalizedLanguageCode == "en"
        }
    }

    private static func normalizedMode(
        _ mode: BatchTranscriptionMode,
        languageCode: String
    ) -> BatchTranscriptionMode {
        guard mode.isEnglishOnly, languageCode != "en" else { return mode }
        return .parakeetV3
    }

    static func normalizedConcurrency(_ value: Int) -> Int {
        min(8, max(1, value))
    }
}

enum LiveTranscriptionPreset: String, Codable, CaseIterable, Equatable, Sendable {
    case lowLatency
    case balanced
    case highAccuracy
    case nemotronBalanced
    case nemotronHighAccuracy
    case dutchUnified

    var label: String {
        switch self {
        case .lowLatency:
            return "Parakeet low latency"
        case .balanced:
            return "Parakeet balanced"
        case .highAccuracy:
            return "Parakeet high accuracy"
        case .nemotronBalanced:
            return "Nemotron balanced"
        case .nemotronHighAccuracy:
            return "Nemotron high accuracy"
        case .dutchUnified:
            return "Nederlands"
        }
    }

    var settingsSummary: String {
        switch self {
        case .lowLatency:
            return "Parakeet EOU with 160 ms chunks for faster partials."
        case .balanced:
            return "Parakeet EOU with 320 ms chunks for the default latency and quality balance."
        case .highAccuracy:
            return "Parakeet EOU with 1280 ms chunks for steadier live text with more delay."
        case .nemotronBalanced:
            return "Nemotron English streaming with 560 ms chunks; higher live quality with more compute."
        case .nemotronHighAccuracy:
            return "Nemotron English streaming with 1120 ms chunks; steadiest live text with more delay."
        case .dutchUnified:
            return "Dutch live transcription with Nemotron Unified. First download is about 1.1 GB."
        }
    }
}

struct SessionFolder: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var createdAt: Date

    init(id: String? = nil, name: String, createdAt: Date = Date()) {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = normalizedName.isEmpty ? "New Folder" : normalizedName
        self.name = fallback
        self.id = id ?? SessionFolder.makeID(from: fallback)
        self.createdAt = createdAt
    }

    static func makeID(from name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pieces = trimmed.split { !$0.isLetter && !$0.isNumber }
        let slug = pieces.joined(separator: "-")
        return slug.isEmpty ? UUID().uuidString.lowercased() : slug
    }
}

struct AutomaticMarkdownExportConfiguration: Codable, Equatable, Sendable {
    static let defaultFileNameTemplate = "{date}-{smart_title}.md"

    var isEnabled: Bool
    var folderPath: String?
    var fileNameTemplate: String

    init(
        isEnabled: Bool = false,
        folderPath: String? = nil,
        fileNameTemplate: String = AutomaticMarkdownExportConfiguration.defaultFileNameTemplate
    ) {
        let normalizedPath = Self.normalizedFolderPath(folderPath)
        self.folderPath = normalizedPath
        self.isEnabled = isEnabled && normalizedPath != nil
        self.fileNameTemplate = Self.normalizedFileNameTemplate(fileNameTemplate)
    }

    var folderURL: URL? {
        guard let folderPath else { return nil }
        return URL(fileURLWithPath: folderPath, isDirectory: true)
    }

    var hasFolder: Bool {
        folderPath != nil
    }

    var folderDisplayName: String {
        guard let folderPath else { return "No folder selected" }
        let url = URL(fileURLWithPath: folderPath, isDirectory: true)
        let name = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? folderPath : name
    }

    static func normalizedFolderPath(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
            .standardizedFileURL
            .path(percentEncoded: false)
    }

    static func normalizedFileNameTemplate(_ rawValue: String?) -> String {
        let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? Self.defaultFileNameTemplate : trimmed
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case folderPath
        case fileNameTemplate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            folderPath: try container.decodeIfPresent(String.self, forKey: .folderPath),
            fileNameTemplate: try container.decodeIfPresent(String.self, forKey: .fileNameTemplate)
                ?? Self.defaultFileNameTemplate
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encodeIfPresent(folderPath, forKey: .folderPath)
        try container.encode(fileNameTemplate, forKey: .fileNameTemplate)
    }
}

enum SettingsQuickProfile: String, CaseIterable, Identifiable, Equatable, Sendable {
    case teamsCallNL
    case teamsCallEN
    case dutchConversation
    case englishInterview
    case quickDictation
    case privacyLight

    var id: String { rawValue }

    var label: String {
        switch self {
        case .teamsCallNL:
            return "Teams / Call (NL)"
        case .teamsCallEN:
            return "Teams / Call (EN)"
        case .dutchConversation:
            return "Nederlands gesprek"
        case .englishInterview:
            return "Engels interview"
        case .quickDictation:
            return "Snelle dictatie"
        case .privacyLight:
            return "Privacy / licht"
        }
    }

    var summary: String {
        switch self {
        case .teamsCallNL:
            return "Mic + systeemaudio, Parakeet Ultra (NL), NL live, Offline VBx, Echo Cancellation & Call Watcher."
        case .teamsCallEN:
            return "Mic + systeemaudio, Parakeet Ultra (EN), Balanced live, Offline VBx, Echo Cancellation & Call Watcher."
        case .dutchConversation:
            return "Microfoon, Parakeet Ultra (NL), Nederlandse live preview & Offline VBx sprekers."
        case .englishInterview:
            return "Microfoon, Parakeet Ultra (EN), Balanced live preview & Offline VBx sprekers."
        case .quickDictation:
            return "Microfoon, Parakeet v3 zonder sprekers & Global Dictation ingeschakeld."
        case .privacyLight:
            return "Parakeet v3 zonder sprekers; bronaudio wordt na transcriptie automatisch verwijderd."
        }
    }

    var systemImage: String {
        switch self {
        case .teamsCallNL:
            return "video"
        case .teamsCallEN:
            return "video.fill"
        case .dutchConversation:
            return "bubble.left.and.bubble.right"
        case .englishInterview:
            return "person.2.wave.2"
        case .quickDictation:
            return "mic.badge.plus"
        case .privacyLight:
            return "lock.shield"
        }
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 8

    var schemaVersion: Int
    var updatedAt: Date
    var modelPreparation: ModelPreparationSnapshot?
    var modelRegistryConfiguration: ModelRegistryConfiguration
    var selectedRecordingSource: RecordingSource
    var isSpeakerDiarizationEnabled: Bool
    var diarizationEngine: DiarizationEngine
    var diarizationExpectedSpeakerCountHint: DiarizationSpeakerCountHint
    var isDiarizationDebugExportEnabled: Bool
    var isLiveTranscriptionEnabled: Bool
    var isDeleteAudioAfterTranscriptionEnabled: Bool
    var isEchoCancellationEnabled: Bool
    var isTranscriptConfidenceVisible: Bool
    var vocabularyBoosting: VocabularyBoostingConfiguration
    var batchTranscription: BatchTranscriptionConfiguration
    var liveTranscriptionPreset: LiveTranscriptionPreset
    var automaticMarkdownExport: AutomaticMarkdownExportConfiguration
    var callWatcher: CallWatcherConfiguration
    var globalDictation: GlobalDictationConfiguration
    var folders: [SessionFolder]
    var sidebarExpandedViewFilterIDs: [String]
    var sidebarExpandedFolderIDs: [String]

    init(
        schemaVersion: Int = AppSettings.currentSchemaVersion,
        updatedAt: Date = Date(),
        modelPreparation: ModelPreparationSnapshot? = nil,
        modelRegistryConfiguration: ModelRegistryConfiguration = .init(),
        selectedRecordingSource: RecordingSource = .microphone,
        isSpeakerDiarizationEnabled: Bool = true,
        diarizationEngine: DiarizationEngine = .offlineVbx,
        diarizationExpectedSpeakerCountHint: DiarizationSpeakerCountHint = .auto,
        isDiarizationDebugExportEnabled: Bool = false,
        isLiveTranscriptionEnabled: Bool = true,
        isDeleteAudioAfterTranscriptionEnabled: Bool = false,
        isEchoCancellationEnabled: Bool = false,
        isTranscriptConfidenceVisible: Bool = false,
        vocabularyBoosting: VocabularyBoostingConfiguration = .init(),
        batchTranscription: BatchTranscriptionConfiguration = .init(),
        liveTranscriptionPreset: LiveTranscriptionPreset = .balanced,
        automaticMarkdownExport: AutomaticMarkdownExportConfiguration = .init(),
        callWatcher: CallWatcherConfiguration = .init(),
        globalDictation: GlobalDictationConfiguration = .init(),
        folders: [SessionFolder] = [],
        sidebarExpandedViewFilterIDs: [String] = [],
        sidebarExpandedFolderIDs: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.modelPreparation = modelPreparation
        self.modelRegistryConfiguration = modelRegistryConfiguration
        self.selectedRecordingSource = selectedRecordingSource
        self.isSpeakerDiarizationEnabled = isSpeakerDiarizationEnabled
        self.diarizationEngine = diarizationEngine
        self.diarizationExpectedSpeakerCountHint = diarizationExpectedSpeakerCountHint.normalized()
        self.isDiarizationDebugExportEnabled = isDiarizationDebugExportEnabled
        self.isLiveTranscriptionEnabled = isLiveTranscriptionEnabled
        self.isDeleteAudioAfterTranscriptionEnabled = isDeleteAudioAfterTranscriptionEnabled
        self.isEchoCancellationEnabled = isEchoCancellationEnabled
        self.isTranscriptConfidenceVisible = isTranscriptConfidenceVisible
        self.vocabularyBoosting = vocabularyBoosting
        self.batchTranscription = batchTranscription.normalized
        self.liveTranscriptionPreset = liveTranscriptionPreset
        self.automaticMarkdownExport = automaticMarkdownExport
        self.callWatcher = callWatcher
        self.globalDictation = globalDictation
        self.folders = folders
        self.sidebarExpandedViewFilterIDs = sidebarExpandedViewFilterIDs
        self.sidebarExpandedFolderIDs = sidebarExpandedFolderIDs
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case updatedAt
        case modelPreparation
        case modelRegistryConfiguration
        case selectedRecordingSource
        case isSpeakerDiarizationEnabled
        case diarizationEngine
        case diarizationExpectedSpeakerCountHint
        case isDiarizationDebugExportEnabled
        case isLiveTranscriptionEnabled
        case isDeleteAudioAfterTranscriptionEnabled
        case isEchoCancellationEnabled
        case isTranscriptConfidenceVisible
        case vocabularyBoosting
        case batchTranscription
        case liveTranscriptionPreset
        case automaticMarkdownExport
        case callWatcher
        case globalDictation
        case folders
        case sidebarExpandedViewFilterIDs
        case sidebarExpandedFolderIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.modelPreparation = try container.decodeIfPresent(ModelPreparationSnapshot.self, forKey: .modelPreparation)
        self.modelRegistryConfiguration = try container.decodeIfPresent(ModelRegistryConfiguration.self, forKey: .modelRegistryConfiguration) ?? .init()
        self.selectedRecordingSource = try container.decodeIfPresent(RecordingSource.self, forKey: .selectedRecordingSource) ?? .microphone
        self.isSpeakerDiarizationEnabled = try container.decodeIfPresent(Bool.self, forKey: .isSpeakerDiarizationEnabled) ?? true
        self.diarizationEngine = try container.decodeIfPresent(DiarizationEngine.self, forKey: .diarizationEngine) ?? .offlineVbx
        self.diarizationExpectedSpeakerCountHint = (
            try container.decodeIfPresent(DiarizationSpeakerCountHint.self, forKey: .diarizationExpectedSpeakerCountHint)
        )?.normalized() ?? .auto
        self.isDiarizationDebugExportEnabled = try container.decodeIfPresent(Bool.self, forKey: .isDiarizationDebugExportEnabled) ?? false
        let decodedLiveTranscriptionEnabled = try container.decodeIfPresent(Bool.self, forKey: .isLiveTranscriptionEnabled)
        self.isLiveTranscriptionEnabled = self.schemaVersion < 4
            ? true
            : (decodedLiveTranscriptionEnabled ?? true)
        self.isDeleteAudioAfterTranscriptionEnabled = try container.decodeIfPresent(Bool.self, forKey: .isDeleteAudioAfterTranscriptionEnabled) ?? false
        self.isEchoCancellationEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEchoCancellationEnabled) ?? false
        self.isTranscriptConfidenceVisible = try container.decodeIfPresent(Bool.self, forKey: .isTranscriptConfidenceVisible) ?? false
        self.vocabularyBoosting = try container.decodeIfPresent(VocabularyBoostingConfiguration.self, forKey: .vocabularyBoosting) ?? .init()
        self.batchTranscription = (
            try container.decodeIfPresent(BatchTranscriptionConfiguration.self, forKey: .batchTranscription)
        )?.normalized ?? .init()
        self.liveTranscriptionPreset = try container.decodeIfPresent(LiveTranscriptionPreset.self, forKey: .liveTranscriptionPreset) ?? .balanced
        self.automaticMarkdownExport = try container.decodeIfPresent(
            AutomaticMarkdownExportConfiguration.self,
            forKey: .automaticMarkdownExport
        ) ?? .init()
        self.callWatcher = try container.decodeIfPresent(
            CallWatcherConfiguration.self,
            forKey: .callWatcher
        ) ?? .init()
        self.globalDictation = try container.decodeIfPresent(
            GlobalDictationConfiguration.self,
            forKey: .globalDictation
        ) ?? .init()
        if self.schemaVersion < 7 && self.globalDictation.shortcut == .controlOptionD {
            self.globalDictation.shortcut = .optionShiftD
        }
        self.folders = try container.decodeIfPresent([SessionFolder].self, forKey: .folders) ?? []
        self.sidebarExpandedViewFilterIDs = try container.decodeIfPresent([String].self, forKey: .sidebarExpandedViewFilterIDs) ?? []
        self.sidebarExpandedFolderIDs = try container.decodeIfPresent([String].self, forKey: .sidebarExpandedFolderIDs) ?? []
    }

    var migratedToCurrentSchema: AppSettings {
        var settings = self
        settings.schemaVersion = Self.currentSchemaVersion
        return settings
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(modelPreparation, forKey: .modelPreparation)
        try container.encode(modelRegistryConfiguration, forKey: .modelRegistryConfiguration)
        try container.encode(selectedRecordingSource, forKey: .selectedRecordingSource)
        try container.encode(isSpeakerDiarizationEnabled, forKey: .isSpeakerDiarizationEnabled)
        try container.encode(diarizationEngine, forKey: .diarizationEngine)
        try container.encode(diarizationExpectedSpeakerCountHint.normalized(), forKey: .diarizationExpectedSpeakerCountHint)
        try container.encode(isDiarizationDebugExportEnabled, forKey: .isDiarizationDebugExportEnabled)
        try container.encode(isLiveTranscriptionEnabled, forKey: .isLiveTranscriptionEnabled)
        try container.encode(isDeleteAudioAfterTranscriptionEnabled, forKey: .isDeleteAudioAfterTranscriptionEnabled)
        try container.encode(isEchoCancellationEnabled, forKey: .isEchoCancellationEnabled)
        try container.encode(isTranscriptConfidenceVisible, forKey: .isTranscriptConfidenceVisible)
        try container.encode(vocabularyBoosting, forKey: .vocabularyBoosting)
        try container.encode(batchTranscription.normalized, forKey: .batchTranscription)
        try container.encode(liveTranscriptionPreset, forKey: .liveTranscriptionPreset)
        try container.encode(automaticMarkdownExport, forKey: .automaticMarkdownExport)
        try container.encode(callWatcher, forKey: .callWatcher)
        try container.encode(globalDictation, forKey: .globalDictation)
        try container.encode(folders, forKey: .folders)
        try container.encode(sidebarExpandedViewFilterIDs, forKey: .sidebarExpandedViewFilterIDs)
        try container.encode(sidebarExpandedFolderIDs, forKey: .sidebarExpandedFolderIDs)
    }
}
