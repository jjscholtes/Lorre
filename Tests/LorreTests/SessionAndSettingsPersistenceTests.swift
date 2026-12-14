import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
import Testing
@testable import Lorre

@Suite("SessionAndSettingsPersistenceTests")
struct SessionAndSettingsPersistenceTests {
    @Test
    func testKnownSpeakerStoreRejectsTraversalInStoredFileName() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreKnownSpeakerTraversalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Plant a file outside the samples directory that a poisoned storedFileName would target.
        let bystanderURL = root.appendingPathComponent("bystander.txt")
        try Data("must-not-be-touched".utf8).write(to: bystanderURL)

        // Hand-craft a known-speakers.json with a path-traversal storedFileName.
        let poisonedJSON = """
        [
          {
            "id" : "K1",
            "displayName" : "Mallory",
            "embedding" : [0.0, 0.0, 0.0],
            "styleVariant" : "filled",
            "createdAt" : "2026-02-23T10:20:01Z",
            "updatedAt" : "2026-02-23T10:20:01Z",
            "enrollmentCount" : 1,
            "referenceClip" : {
              "sourceFileName" : "evil.m4a",
              "storedFileName" : "../bystander.txt",
              "durationSeconds" : 1.0,
              "sampleRate" : 16000,
              "importedAt" : "2026-02-23T10:20:01Z"
            }
          }
        ]
        """
        try poisonedJSON.data(using: .utf8)?.write(to: root.appendingPathComponent("known-speakers.json"))

        let store = KnownSpeakerStore(baseURL: root)
        let speakers = try await store.load()
        XCTAssertEqual(speakers.count, 1)

        let resolvedURL = await store.referenceAudioURL(for: speakers[0])
        XCTAssertNil(resolvedURL, "Path-traversing storedFileName must not resolve to a URL")

        try await store.deleteSpeaker(id: speakers[0].id)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: bystanderURL.path(percentEncoded: false)),
            "Deleting a speaker with a poisoned storedFileName must not delete files outside the samples directory"
        )
    }

    @Test
    func testFileSessionStoreAtomicUpdatePinsManifestIDToFolderID() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreAtomicManifestIDTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let created = try await store.createSession(
            NewSessionDraft(
                title: "Original",
                folderId: nil,
                status: .ready,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )

        let poisonedID = UUID()
        var poisoned = created
        poisoned.id = poisonedID
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let sessionDir = await store.sessionDirectoryURL(for: created.id)
        try encoder.encode(poisoned).write(to: sessionDir.appendingPathComponent("session.json"))

        let updated = try await store.updateSession(id: created.id) { manifest in
            manifest.title = "Recovered"
        }

        XCTAssertEqual(updated.id, created.id)
        XCTAssertEqual(updated.title, "Recovered")
        let reloaded = try await store.loadSession(id: created.id)
        XCTAssertEqual(reloaded?.id, created.id)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent("sessions").appendingPathComponent(poisonedID.uuidString).path(percentEncoded: false))
        )
    }

    @Test
    func testFileSessionStoreRoundTripPersistsSessionAndTranscript() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)

        let created = try await store.createSession(
            NewSessionDraft(
                title: "Test Session",
                folderId: nil,
                status: .processing,
                durationSeconds: 12.5,
                recordingSource: .microphoneAndSystemAudio,
                audioFileName: "audio.caf",
                microphoneStemFileName: "microphone.caf",
                systemAudioStemFileName: "system-audio.caf",
                recordedAt: Date()
            )
        )

        var session = created
        session.status = .ready
        session.transcriptFileName = "transcript.json"
        session.updatedAt = Date()
        try await store.updateSession(session)

        let transcript = TranscriptDocument(
            sessionId: created.id,
            sourceEngine: "TestEngine",
            segments: [
                TranscriptSegment(startMs: 0, endMs: 1000, text: "Hello world", speakerId: "S1")
            ],
            speakers: [
                SpeakerProfile.defaultProfile(id: "S1"),
                SpeakerProfile.defaultProfile(id: "UNK")
            ]
        )
        try await store.saveTranscript(transcript)

        let loadedSessions = try await store.loadSessions()
        XCTAssertEqual(loadedSessions.count, 1)
        XCTAssertEqual(loadedSessions.first?.status, .ready)
        XCTAssertEqual(loadedSessions.first?.recordingSource, .microphoneAndSystemAudio)
        XCTAssertEqual(loadedSessions.first?.audioFileName, "audio.caf")
        XCTAssertEqual(loadedSessions.first?.microphoneStemFileName, "microphone.caf")
        XCTAssertEqual(loadedSessions.first?.systemAudioStemFileName, "system-audio.caf")
        XCTAssertNil(loadedSessions.first?.audioDeletedAt)
        XCTAssertEqual(loadedSessions.first?.hasRetainedAudio, true)

        let loadedTranscript = try await store.loadTranscript(sessionId: created.id)
        XCTAssertEqual(loadedTranscript?.segments.first?.text, "Hello world")
        XCTAssertEqual(loadedTranscript?.speakers.first(where: { $0.id == "S1" })?.safeDisplayName, "Speaker S1")
        XCTAssertEqual(loadedTranscript?.alternatives, [])
    }

    @Test
    func testLocalMetricsLoggerWritesJSONLines() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreMetricsTests-\(UUID().uuidString)", isDirectory: true)
        let logger = LocalMetricsLogger(baseURL: root)

        await logger.log(name: "app_opened")
        await logger.log(name: "record_started", sessionId: UUID(), attributes: ["source": "test"])

        let fileURL = root.appendingPathComponent("metrics.jsonl")
        let data = try Data(contentsOf: fileURL)
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n")

        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"name\":\"app_opened\""))
        XCTAssertTrue(lines[1].contains("\"name\":\"record_started\""))
    }

    @Test
    func testLocalMetricsLoggerSanitizesSensitiveAttributes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreMetricsSanitizerTests-\(UUID().uuidString)", isDirectory: true)
        let logger = LocalMetricsLogger(baseURL: root)

        await logger.log(
            name: "privacy_check",
            attributes: [
                "app": "Zoom",
                "custom_base_url": "https://models.internal.example.com/private",
                "duration_seconds": "12.34",
                "error": "Could not read /Users/alice/Secret Call.m4a",
                "file": "Client Alice Call.m4a",
                "folder_id": "client-research",
                "notes": "private note text",
                "source": "microphone",
                "speaker_name": "Alice",
                "target_app": "Notes",
                "target_bundle": "com.apple.Notes"
            ]
        )

        let fileURL = root.appendingPathComponent("metrics.jsonl")
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let event = try decoder.decode(LocalMetricEvent.self, from: data)

        XCTAssertEqual(event.attributes["app_present"], "true")
        XCTAssertEqual(event.attributes["custom_base_url_configured"], "true")
        XCTAssertEqual(event.attributes["duration_seconds"], "12.34")
        XCTAssertEqual(event.attributes["error"], "redacted")
        XCTAssertEqual(event.attributes["file_extension"], "m4a")
        XCTAssertEqual(event.attributes["folder_id"], "redacted")
        XCTAssertEqual(event.attributes["source"], "microphone")
        XCTAssertEqual(event.attributes["speaker_name_present"], "true")
        XCTAssertEqual(event.attributes["target_app_present"], "true")
        XCTAssertEqual(event.attributes["target_bundle_present"], "true")
        XCTAssertNil(event.attributes["app"])
        XCTAssertNil(event.attributes["custom_base_url"])
        XCTAssertNil(event.attributes["file"])
        XCTAssertNil(event.attributes["notes"])
        XCTAssertNil(event.attributes["speaker_name"])
        XCTAssertNil(event.attributes["target_app"])
        XCTAssertNil(event.attributes["target_bundle"])
    }

    @Test
    func testAppSettingsStorePersistsModelPreparationSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreSettingsTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let empty = try await store.load()
        XCTAssertNil(empty.modelPreparation)

        let snapshot = ModelPreparationSnapshot(
            preparedAt: Date(timeIntervalSince1970: 1_700_000_000),
            runtimeStatusSummary: "FluidAudio available",
            componentVersionsSummary: "ASR v3 • Silero VAD • Offline diarizer"
        )
        _ = try await store.recordModelPreparation(snapshot)

        let loaded = try await store.load()
        XCTAssertEqual(loaded.modelPreparation, snapshot)
        XCTAssertEqual(loaded.schemaVersion, AppSettings.currentSchemaVersion)
    }

    @Test
    func testAppSettingsStorePersistsModelRegistryConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreRegistrySettingsTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertTrue(initial.modelRegistryConfiguration.isDefault)

        _ = try await store.setModelRegistryConfiguration(
            ModelRegistryConfiguration(customBaseURL: "https://models.internal.example.com///")
        )

        let loaded = try await store.load()
        XCTAssertEqual(loaded.modelRegistryConfiguration.normalizedBaseURL, "https://models.internal.example.com")
        XCTAssertEqual(loaded.modelRegistryConfiguration.summaryLabel, "https://models.internal.example.com")
    }

    @Test
    func testModelRegistryConfigurationRequiresHTTPSURL() throws {
        _ = try ModelRegistryConfiguration().validatedForModelDownloads()

        let https = try ModelRegistryConfiguration(
            customBaseURL: "https://models.internal.example.com///"
        ).validatedForModelDownloads()
        XCTAssertEqual(https.normalizedBaseURL, "https://models.internal.example.com")

        XCTAssertThrowsError(
            try ModelRegistryConfiguration(customBaseURL: "http://models.internal.example.com").validatedForModelDownloads()
        )
        XCTAssertThrowsError(
            try ModelRegistryConfiguration(customBaseURL: "ftp://models.internal.example.com").validatedForModelDownloads()
        )
        XCTAssertThrowsError(
            try ModelRegistryConfiguration(customBaseURL: "custom://models.internal.example.com").validatedForModelDownloads()
        )
        XCTAssertThrowsError(
            try ModelRegistryConfiguration(customBaseURL: "https:///models").validatedForModelDownloads()
        )
    }

    @Test
    func testAppSettingsStoreRejectsNonHTTPSModelRegistryConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreRegistryRejectionTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        do {
            _ = try await store.setModelRegistryConfiguration(
                ModelRegistryConfiguration(customBaseURL: "http://models.internal.example.com")
            )
            XCTFail("Expected non-HTTPS registry URL to be rejected.")
        } catch {
        }

        let loaded = try await store.load()
        XCTAssertTrue(loaded.modelRegistryConfiguration.isDefault)
    }

    @Test
    func testSafeSessionFileResolverRejectsTraversalAndNestedPaths() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreSafeSessionFileTests-\(UUID().uuidString)", isDirectory: true)
        let sessionDirectory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)

        let valid = try SafeSessionFileResolver.fileURL(named: "audio.m4a", in: sessionDirectory)
        XCTAssertEqual(valid.standardizedFileURL, sessionDirectory.appendingPathComponent("audio.m4a").standardizedFileURL)

        for invalidName in ["", "../audio.m4a", "../../audio.m4a", "nested/audio.m4a", "nested\\audio.m4a", "/tmp/audio.m4a", "~/.ssh/id_rsa"] {
            XCTAssertThrowsError(
                try SafeSessionFileResolver.fileURL(named: invalidName, in: sessionDirectory),
                "Expected \(invalidName) to be rejected."
            )
        }
    }

    @Test
    func testAppSettingsStorePersistsSelectedRecordingSource() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreRecordingSourceSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertEqual(initial.selectedRecordingSource, .microphone)

        _ = try await store.setSelectedRecordingSource(.microphoneAndSystemAudio)

        let loaded = try await store.load()
        XCTAssertEqual(loaded.selectedRecordingSource, .microphoneAndSystemAudio)
    }

    @Test
    func testFileSessionStoreDeleteRemovesSessionDirectory() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDeleteTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)

        let created = try await store.createSession(
            NewSessionDraft(
                title: "Delete Me",
                folderId: nil,
                status: .ready,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )

        let sessionDir = await store.sessionDirectoryURL(for: created.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionDir.path(percentEncoded: false)))

        try await store.deleteSession(id: created.id)

        let loaded = try await store.loadSession(id: created.id)
        XCTAssertNil(loaded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.path(percentEncoded: false)))
    }

    @Test
    func testFileSessionStoreDoesNotRecreateDeletedSessionOnUpdateOrTranscriptSave() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDeletedSessionMutationTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let created = try await store.createSession(
            NewSessionDraft(
                title: "Deleted Session",
                folderId: nil,
                status: .processing,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )
        let sessionDir = await store.sessionDirectoryURL(for: created.id)

        try await store.deleteSession(id: created.id)

        do {
            try await store.updateSession(created)
            XCTFail("Expected updateSession to reject deleted session")
        } catch LorreError.sessionNotFound {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let transcript = TranscriptDocument(
            sessionId: created.id,
            sourceEngine: "TestEngine",
            segments: [TranscriptSegment(startMs: 0, endMs: 500, text: "orphan", speakerId: "S1")],
            speakers: [SpeakerProfile.defaultProfile(id: "S1")]
        )
        do {
            try await store.saveTranscript(transcript)
            XCTFail("Expected saveTranscript to reject deleted session")
        } catch LorreError.sessionNotFound {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.path(percentEncoded: false)))
    }

    @Test
    func testFileSessionStoreSurfacesDamagedSessionManifests() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDamagedSessionTests-\(UUID().uuidString)", isDirectory: true)
        let damagedID = UUID()
        let sessionDir = root
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(damagedID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: sessionDir.appendingPathComponent("session.json"))

        let store = FileSessionStore(baseURL: root)
        let sessions = try await store.loadSessions()

        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.id, damagedID)
        XCTAssertEqual(sessions.first?.status, .error)
        XCTAssertEqual(sessions.first?.displayTitle, "Damaged Session")
        XCTAssertEqual(sessions.first?.hasRetainedAudio, false)
        XCTAssertTrue(sessions.first?.lastErrorMessage?.contains("Session metadata could not be read") == true)
    }

    @Test
    func testAppSettingsStoreMigratesLegacySettingsWithoutFoldersField() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreLegacySettingsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let legacyJSON = """
        {
          "modelPreparation" : {
            "componentVersionsSummary" : "ASR v3 • Silero VAD • Offline diarizer",
            "preparedAt" : "2026-02-23T10:20:01Z",
            "runtimeStatusSummary" : "FluidAudio available"
          },
          "isLiveTranscriptionEnabled" : false,
          "schemaVersion" : 1,
          "updatedAt" : "2026-02-23T10:20:01Z"
        }
        """
        try legacyJSON.data(using: .utf8)?.write(to: root.appendingPathComponent("settings.json"))

        let store = AppSettingsStore(baseURL: root)
        let initialFolders = try await store.loadFolders()
        XCTAssertEqual(initialFolders, [])

        _ = try await store.createFolder(named: "Interviews")
        let folders = try await store.loadFolders()

        XCTAssertEqual(folders.count, 1)
        XCTAssertEqual(folders[0].name, "Interviews")
        let settings = try await store.load()
        XCTAssertEqual(settings.folders.count, 1)
        XCTAssertEqual(settings.schemaVersion, AppSettings.currentSchemaVersion)
        XCTAssertTrue(settings.isSpeakerDiarizationEnabled)
        XCTAssertEqual(settings.diarizationEngine, .offlineVbx)
        XCTAssertTrue(settings.isLiveTranscriptionEnabled)
        XCTAssertEqual(settings.diarizationExpectedSpeakerCountHint, .auto)
        XCTAssertFalse(settings.isDiarizationDebugExportEnabled)
        XCTAssertTrue(settings.modelRegistryConfiguration.isDefault)
        XCTAssertEqual(settings.selectedRecordingSource, .microphone)
        XCTAssertFalse(settings.isDeleteAudioAfterTranscriptionEnabled)
        XCTAssertFalse(settings.vocabularyBoosting.isEnabled)
        XCTAssertEqual(settings.vocabularyBoosting.simpleFormatTerms, "")
        XCTAssertEqual(settings.batchTranscription, BatchTranscriptionConfiguration())
        XCTAssertEqual(settings.liveTranscriptionPreset, .balanced)
        XCTAssertEqual(settings.automaticMarkdownExport, AutomaticMarkdownExportConfiguration())
        XCTAssertEqual(settings.globalDictation, GlobalDictationConfiguration())
    }

    @Test
    func testAppSettingsStoreRejectsDuplicateFolderNamesWithoutHanging() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDuplicateFolderTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        _ = try await store.createFolder(named: "Interviews")

        do {
            _ = try await store.createFolder(named: " interviews ")
            XCTFail("Expected duplicate folder creation to fail")
        } catch LorreError.persistenceFailed(let message) {
            XCTAssertTrue(message.localizedCaseInsensitiveContains("already exists"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let folders = try await store.loadFolders()
        XCTAssertEqual(folders.count, 1)
    }

    @Test
    func testSessionStoreAtomicTransformPreservesConcurrentSessionFields() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreAtomicSessionUpdateTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let created = try await store.createSession(
            NewSessionDraft(
                title: "Original",
                folderId: nil,
                status: .processing,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )

        async let renamed: SessionManifest = store.updateSession(id: created.id) { session in
            session.title = "Renamed"
            session.dirtyFlags.titleEdited = true
        }
        async let progressed: SessionManifest = store.updateSession(id: created.id) { session in
            session.processing = ProcessingSummary(
                queuedAt: session.processing.queuedAt,
                startedAt: Date(),
                completedAt: nil,
                progressPhase: .transcribing,
                progressLabel: "Transcribing",
                progressFraction: 0.4
            )
        }

        _ = try await (renamed, progressed)
        let loaded = try await store.loadSession(id: created.id)
        XCTAssertEqual(loaded?.title, "Renamed")
        XCTAssertEqual(loaded?.processing.progressLabel, "Transcribing")
        XCTAssertEqual(loaded?.dirtyFlags.titleEdited, true)
    }

    @Test
    func testTranscriptDocumentDecodesLegacyJSONWithEmptyAlternatives() throws {
        let legacyJSON = """
        {
          "schemaVersion" : 1,
          "sessionId" : "5E3D20E5-D3B3-430D-980B-8699A28EC4C0",
          "sourceEngine" : "FluidAudio-AsrManager-v3",
          "segments" : [
            {
              "id" : "11111111-1111-1111-1111-111111111111",
              "startMs" : 0,
              "endMs" : 1200,
              "text" : "Legacy transcript",
              "speakerId" : "S1",
              "isEdited" : false
            }
          ],
          "speakers" : [
            {
              "id" : "S1",
              "displayName" : "Speaker S1",
              "styleVariant" : "filled",
              "isUserRenamed" : false
            }
          ],
          "createdAt" : "2026-02-23T10:20:01Z",
          "updatedAt" : "2026-02-23T10:21:01Z"
        }
        """

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let transcript = try decoder.decode(TranscriptDocument.self, from: Data(legacyJSON.utf8))

        XCTAssertEqual(transcript.languageHint, "en")
        XCTAssertEqual(transcript.alternatives, [])
        XCTAssertEqual(transcript.segments.first?.text, "Legacy transcript")
    }

    @Test
    func testSessionManifestDecodesLegacyJSONWithoutRecordingSourceMetadata() throws {
        let legacyJSON = """
        {
          "audioFileName" : "audio.m4a",
          "createdAt" : "2026-02-23T10:20:01Z",
          "dirtyFlags" : {
            "speakerEdited" : false,
            "titleEdited" : false,
            "transcriptEdited" : false
          },
          "exports" : [],
          "id" : "5E3D20E5-D3B3-430D-980B-8699A28EC4C0",
          "processing" : {},
          "status" : "ready",
          "title" : "Legacy Session",
          "updatedAt" : "2026-02-23T10:21:01Z"
        }
        """

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let session = try decoder.decode(SessionManifest.self, from: Data(legacyJSON.utf8))

        XCTAssertEqual(session.recordingSource, .microphone)
        XCTAssertNil(session.microphoneStemFileName)
        XCTAssertNil(session.systemAudioStemFileName)
        XCTAssertEqual(session.audioFileName, "audio.m4a")
        XCTAssertNil(session.audioDeletedAt)
        XCTAssertTrue(session.hasRetainedAudio)
    }

    @Test
    func testSessionManifestRequiresPersistedID() throws {
        let legacyJSONWithoutID = """
        {
          "audioFileName" : "audio.m4a",
          "createdAt" : "2026-02-23T10:20:01Z",
          "dirtyFlags" : {
            "speakerEdited" : false,
            "titleEdited" : false,
            "transcriptEdited" : false
          },
          "exports" : [],
          "processing" : {},
          "status" : "ready",
          "title" : "Missing ID",
          "updatedAt" : "2026-02-23T10:21:01Z"
        }
        """

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        XCTAssertThrowsError(try decoder.decode(SessionManifest.self, from: Data(legacyJSONWithoutID.utf8)))
    }

    @Test
    func testKnownSpeakerStoreRoundTripCopiesReferenceClipAndDeletesIt() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreKnownSpeakerTests-\(UUID().uuidString)", isDirectory: true)
        let store = KnownSpeakerStore(baseURL: root)

        let sourceURL = root.appendingPathComponent("alice.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("speaker-sample".utf8).write(to: sourceURL)

        let saved = try await store.saveNewSpeaker(
            displayName: "Alice",
            embedding: [0.1, 0.2, 0.3],
            referenceAudioURL: sourceURL,
            enrollmentData: KnownSpeakerEnrollmentData(
                embedding: [0.1, 0.2, 0.3],
                durationSeconds: 3.5,
                sampleRate: 16_000
            )
        )

        let loaded = try await store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.safeDisplayName, "Alice")
        XCTAssertEqual(loaded.first?.referenceClip?.sourceFileName, "alice.m4a")
        XCTAssertEqual(loaded.first?.referenceClip?.durationSeconds, 3.5)

        let storedReferenceURL = await store.referenceAudioURL(for: saved)
        XCTAssertNotNil(storedReferenceURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedReferenceURL!.path(percentEncoded: false)))

        try await store.deleteSpeaker(id: saved.id)

        let afterDelete = try await store.load()
        XCTAssertTrue(afterDelete.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storedReferenceURL!.path(percentEncoded: false)))
    }

    @Test
    func testKnownSpeakerStoreRejectsReferenceClipTraversalLoadedFromJSON() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreKnownSpeakerTraversalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = KnownSpeakerStore(baseURL: root)
        let speaker = KnownSpeaker(
            id: "K1",
            displayName: "Mallory",
            embedding: [0.1],
            styleVariant: .filled,
            referenceClip: KnownSpeakerReferenceClip(
                sourceFileName: "sample.m4a",
                storedFileName: "../../outside.m4a",
                durationSeconds: 1,
                sampleRate: 16_000,
                importedAt: Date()
            )
        )

        let url = await store.referenceAudioURL(for: speaker)
        XCTAssertNil(url)
    }

    @Test
    func testKnownSpeakerStoreUpdateReplacesEmbeddingAndReferenceClip() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreKnownSpeakerUpdateTests-\(UUID().uuidString)", isDirectory: true)
        let store = KnownSpeakerStore(baseURL: root)

        let originalURL = root.appendingPathComponent("bob-original.m4a")
        let updatedURL = root.appendingPathComponent("bob-updated.wav")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: originalURL)
        try Data("updated".utf8).write(to: updatedURL)

        let saved = try await store.saveNewSpeaker(
            displayName: "Bob",
            embedding: [0.1, 0.0, 0.9],
            referenceAudioURL: originalURL,
            enrollmentData: KnownSpeakerEnrollmentData(
                embedding: [0.1, 0.0, 0.9],
                durationSeconds: 2.0,
                sampleRate: 16_000
            )
        )

        var updatedSpeaker = saved
        updatedSpeaker.embedding = [0.9, 0.0, 0.1]
        updatedSpeaker.enrollmentCount = 2
        updatedSpeaker.updatedAt = Date(timeIntervalSince1970: 1_700_000_200)
        let updated = try await store.updateSpeaker(
            updatedSpeaker,
            replacingReferenceAudioAt: updatedURL,
            enrollmentData: KnownSpeakerEnrollmentData(
                embedding: [0.9, 0.0, 0.1],
                durationSeconds: 4.0,
                sampleRate: 16_000
            )
        )

        XCTAssertEqual(updated.embedding, [0.9, 0.0, 0.1])
        XCTAssertEqual(updated.enrollmentCount, 2)
        XCTAssertEqual(updated.referenceClip?.sourceFileName, "bob-updated.wav")
        XCTAssertEqual(updated.referenceClip?.durationSeconds, 4.0)

        let storedReferenceURL = await store.referenceAudioURL(for: updated)
        XCTAssertNotNil(storedReferenceURL)
        let storedData = try Data(contentsOf: storedReferenceURL!)
        XCTAssertEqual(String(decoding: storedData, as: UTF8.self), "updated")
    }

    @Test
    func testKnownSpeakerStoreKeepsExistingReferenceClipWhenReplacementCopyFails() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreKnownSpeakerAtomicReplaceTests-\(UUID().uuidString)", isDirectory: true)
        let store = KnownSpeakerStore(baseURL: root)

        let originalURL = root.appendingPathComponent("carol-original.m4a")
        let missingReplacementURL = root.appendingPathComponent("missing-replacement.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: originalURL)

        let saved = try await store.saveNewSpeaker(
            displayName: "Carol",
            embedding: [0.1, 0.2, 0.3],
            referenceAudioURL: originalURL,
            enrollmentData: KnownSpeakerEnrollmentData(
                embedding: [0.1, 0.2, 0.3],
                durationSeconds: 2.5,
                sampleRate: 16_000
            )
        )
        let storedReferenceURL = await store.referenceAudioURL(for: saved)
        XCTAssertNotNil(storedReferenceURL)

        do {
            _ = try await store.updateSpeaker(
                saved,
                replacingReferenceAudioAt: missingReplacementURL,
                enrollmentData: KnownSpeakerEnrollmentData(
                    embedding: [0.3, 0.2, 0.1],
                    durationSeconds: 3.0,
                    sampleRate: 16_000
                )
            )
            XCTFail("Expected missing replacement clip to throw")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: storedReferenceURL!.path(percentEncoded: false)))
            let retainedData = try Data(contentsOf: storedReferenceURL!)
            XCTAssertEqual(String(decoding: retainedData, as: UTF8.self), "original")
        }
    }

    @Test
    func testAppSettingsStoreRenameDeleteFolderAndPersistSidebarExpansion() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreFolderSettingsTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let interviews = try await store.createFolder(named: "Interviews")
        let notes = try await store.createFolder(named: "Notes")

        _ = try await store.saveSidebarExpansion(
            expandedViewFilterIDs: ["all", "ready"],
            expandedFolderIDs: [interviews.id, notes.id]
        )

        let renamed = try await store.renameFolder(id: interviews.id, to: "Client Interviews")
        XCTAssertEqual(renamed.id, interviews.id)
        XCTAssertEqual(renamed.name, "Client Interviews")

        try await store.deleteFolder(id: notes.id)

        let loaded = try await store.load()
        XCTAssertEqual(loaded.folders.map(\.id), [interviews.id])
        XCTAssertEqual(loaded.folders.first?.name, "Client Interviews")
        XCTAssertEqual(loaded.sidebarExpandedViewFilterIDs, ["all", "ready"])
        XCTAssertEqual(loaded.sidebarExpandedFolderIDs, [interviews.id])
    }

    @Test
    func testAppSettingsStoreRenameFolderRejectsDuplicateNamesCaseInsensitive() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreFolderRenameDuplicateTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        _ = try await store.createFolder(named: "Interviews")
        let notes = try await store.createFolder(named: "Notes")

        do {
            _ = try await store.renameFolder(id: notes.id, to: " interviews ")
            XCTFail("Expected duplicate-name rename to throw")
        } catch {
            guard case let LorreError.persistenceFailed(message) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertTrue(message.localizedCaseInsensitiveContains("already exists"))
        }
    }

    @Test
    func testAppSettingsStorePersistsSpeakerDiarizationToggle() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDiarizationSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertTrue(initial.isSpeakerDiarizationEnabled)

        _ = try await store.setSpeakerDiarizationEnabled(false)
        let disabled = try await store.load()
        XCTAssertFalse(disabled.isSpeakerDiarizationEnabled)

        _ = try await store.setSpeakerDiarizationEnabled(true)
        let enabled = try await store.load()
        XCTAssertTrue(enabled.isSpeakerDiarizationEnabled)
    }

    @Test
    func testAppSettingsStorePersistsDiarizationTuningOptions() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDiarizationTuningSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertEqual(initial.diarizationExpectedSpeakerCountHint, .auto)
        XCTAssertFalse(initial.isDiarizationDebugExportEnabled)

        _ = try await store.setDiarizationExpectedSpeakerCountHint(.range(min: 2, max: 4))
        _ = try await store.setDiarizationDebugExportEnabled(true)

        let loaded = try await store.load()
        XCTAssertEqual(loaded.diarizationExpectedSpeakerCountHint, .range(min: 2, max: 4))
        XCTAssertTrue(loaded.isDiarizationDebugExportEnabled)
    }

    @Test
    func testAppSettingsStorePersistsDiarizationEngine() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDiarizationEngineSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertEqual(initial.diarizationEngine, .offlineVbx)

        _ = try await store.setDiarizationEngine(.sortformer)
        let sortformer = try await store.load()
        XCTAssertEqual(sortformer.diarizationEngine, .sortformer)

        _ = try await store.setDiarizationEngine(.lsEend)
        let lsEend = try await store.load()
        XCTAssertEqual(lsEend.diarizationEngine, .lsEend)
    }

    @Test
    func testAppSettingsStorePersistsLiveTranscriptionToggle() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreLiveTranscriptSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertTrue(initial.isLiveTranscriptionEnabled)

        _ = try await store.setLiveTranscriptionEnabled(false)
        let disabled = try await store.load()
        XCTAssertFalse(disabled.isLiveTranscriptionEnabled)

        _ = try await store.setLiveTranscriptionEnabled(true)
        let enabled = try await store.load()
        XCTAssertTrue(enabled.isLiveTranscriptionEnabled)
    }

    @Test
    func testAppSettingsStorePersistsBatchTranscriptionConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreBatchTranscriptionSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertEqual(initial.batchTranscription, BatchTranscriptionConfiguration())

        _ = try await store.setBatchTranscriptionConfiguration(
            BatchTranscriptionConfiguration(
                mode: .parakeetV3WithCohereQualityPass,
                languageCode: "NL",
                parallelChunkConcurrency: 12
            )
        )

        let loaded = try await store.load()
        XCTAssertEqual(loaded.batchTranscription.mode, .parakeetV3WithCohereQualityPass)
        XCTAssertEqual(loaded.batchTranscription.languageCode, "nl")
        XCTAssertEqual(loaded.batchTranscription.parallelChunkConcurrency, 8)
    }

    @Test
    func testParakeetUltraIsAvailableForEveryLanguageAndPersists() async throws {
        for code in BatchTranscriptionConfiguration.supportedLanguageCodes {
            XCTAssertTrue(
                BatchTranscriptionConfiguration.availableModes(forLanguageCode: code)
                    .contains(.parakeetUltra)
            )
        }

        let normalized = BatchTranscriptionConfiguration(mode: .parakeetUltra, languageCode: "nl")
        XCTAssertEqual(normalized.mode, .parakeetUltra)
        XCTAssertFalse(BatchTranscriptionMode.parakeetUltra.isEnglishOnly)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreParakeetUltraTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)
        _ = try await store.setBatchTranscriptionConfiguration(normalized)

        let loaded = try await store.load()
        XCTAssertEqual(loaded.batchTranscription.mode, .parakeetUltra)
        XCTAssertEqual(loaded.batchTranscription.languageCode, "nl")
    }

    @Test
    func testParakeetV2BatchModeIsEnglishOnly() async throws {
        XCTAssertTrue(
            BatchTranscriptionConfiguration.availableModes(forLanguageCode: "EN")
                .contains(.parakeetV2English)
        )
        XCTAssertFalse(
            BatchTranscriptionConfiguration.availableModes(forLanguageCode: "NL")
                .contains(.parakeetV2English)
        )

        let normalized = BatchTranscriptionConfiguration(
            mode: .parakeetV2English,
            languageCode: "nl",
            parallelChunkConcurrency: 4
        )
        XCTAssertEqual(normalized.mode, .parakeetV3)
        XCTAssertEqual(normalized.languageCode, "nl")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreParakeetV2EnglishOnlyTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)
        _ = try await store.setBatchTranscriptionConfiguration(
            BatchTranscriptionConfiguration(
                mode: .parakeetV2English,
                languageCode: "en",
                parallelChunkConcurrency: 2
            )
        )

        let loaded = try await store.load()
        XCTAssertEqual(loaded.batchTranscription.mode, .parakeetV2English)
        XCTAssertEqual(loaded.batchTranscription.languageCode, "en")
    }

    @Test
    func testAppSettingsStorePersistsLiveTranscriptionPreset() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreLivePresetSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertEqual(initial.liveTranscriptionPreset, .balanced)

        _ = try await store.setLiveTranscriptionPreset(.nemotronBalanced)
        let loaded = try await store.load()
        XCTAssertEqual(loaded.liveTranscriptionPreset, .nemotronBalanced)

        _ = try await store.setLiveTranscriptionPreset(.dutchUnified)
        let reopened = try await AppSettingsStore(baseURL: root).load()
        XCTAssertEqual(reopened.liveTranscriptionPreset, .dutchUnified)
    }

    @Test
    func testAppSettingsStorePersistsDeleteAudioAfterTranscriptionToggle() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDeleteAudioSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertFalse(initial.isDeleteAudioAfterTranscriptionEnabled)

        _ = try await store.setDeleteAudioAfterTranscriptionEnabled(true)
        let enabled = try await store.load()
        XCTAssertTrue(enabled.isDeleteAudioAfterTranscriptionEnabled)

        _ = try await store.setDeleteAudioAfterTranscriptionEnabled(false)
        let disabled = try await store.load()
        XCTAssertFalse(disabled.isDeleteAudioAfterTranscriptionEnabled)
    }

    @Test
    func testAppSettingsStorePersistsAutomaticMarkdownExportConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreAutoMarkdownExportSettingTests-\(UUID().uuidString)", isDirectory: true)
        let exportFolder = root.appendingPathComponent("exports", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertFalse(initial.automaticMarkdownExport.isEnabled)
        XCTAssertNil(initial.automaticMarkdownExport.folderPath)
        XCTAssertEqual(
            initial.automaticMarkdownExport.fileNameTemplate,
            AutomaticMarkdownExportConfiguration.defaultFileNameTemplate
        )

        _ = try await store.setAutomaticMarkdownExportFolderURL(exportFolder)
        let configured = try await store.load()
        XCTAssertTrue(configured.automaticMarkdownExport.isEnabled)
        XCTAssertEqual(
            configured.automaticMarkdownExport.folderPath,
            exportFolder.standardizedFileURL.path(percentEncoded: false)
        )

        _ = try await store.setAutomaticMarkdownExportEnabled(false)
        let disabled = try await store.load()
        XCTAssertFalse(disabled.automaticMarkdownExport.isEnabled)
        XCTAssertEqual(
            disabled.automaticMarkdownExport.folderPath,
            exportFolder.standardizedFileURL.path(percentEncoded: false)
        )

        _ = try await store.setAutomaticMarkdownExportFileNameTemplate("{datetime}-{speaker_count}-{keywords}")
        let templated = try await store.load()
        XCTAssertFalse(templated.automaticMarkdownExport.isEnabled)
        XCTAssertEqual(templated.automaticMarkdownExport.fileNameTemplate, "{datetime}-{speaker_count}-{keywords}")
    }

    @Test
    func testAppSettingsStorePersistsGlobalDictationConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreGlobalDictationSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertFalse(initial.globalDictation.isEnabled)
        XCTAssertEqual(initial.globalDictation.shortcut, .optionShiftD)

        _ = try await store.saveGlobalDictationConfiguration(
            GlobalDictationConfiguration(
                isEnabled: true,
                shortcut: .commandOptionShiftD
            )
        )
        let configured = try await store.load()
        XCTAssertTrue(configured.globalDictation.isEnabled)
        XCTAssertEqual(configured.globalDictation.shortcut, .commandOptionShiftD)

        _ = try await store.setGlobalDictationShortcut(.optionShiftSpace)
        let shortcutChanged = try await store.load()
        XCTAssertEqual(shortcutChanged.globalDictation.shortcut, .optionShiftSpace)

        _ = try await store.setGlobalDictationEnabled(false)
        let disabled = try await store.load()
        XCTAssertFalse(disabled.globalDictation.isEnabled)
        XCTAssertEqual(disabled.globalDictation.shortcut, .optionShiftSpace)
    }

    @Test
    func testAppSettingsMigratesLegacyControlGlobalDictationShortcut() async throws {
        let legacyJSON = """
        {
          "schemaVersion" : 6,
          "globalDictation" : {
            "isEnabled" : true,
            "shortcut" : "controlOptionD",
            "retainsSnippets" : false
          }
        }
        """

        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))

        XCTAssertTrue(settings.globalDictation.isEnabled)
        XCTAssertEqual(settings.globalDictation.shortcut, .optionShiftD)
    }

    @Test
    func testAppSettingsStorePersistsVocabularyBoostingConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreVocabularyBoostingSettingTests-\(UUID().uuidString)", isDirectory: true)
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        XCTAssertFalse(initial.vocabularyBoosting.isEnabled)
        XCTAssertEqual(initial.vocabularyBoosting.simpleFormatTerms, "")

        let saved = try await store.saveVocabularyBoosting(
            VocabularyBoostingConfiguration(
                isEnabled: true,
                simpleFormatTerms: """
                Lorre: lore, lora
                FluidAudio
                """
            )
        )
        XCTAssertTrue(saved.vocabularyBoosting.isEnabled)
        XCTAssertTrue(saved.vocabularyBoosting.simpleFormatTerms.contains("Lorre"))

        let reloaded = try await store.load()
        XCTAssertTrue(reloaded.vocabularyBoosting.isEnabled)
        XCTAssertTrue(reloaded.vocabularyBoosting.simpleFormatTerms.contains("FluidAudio"))
    }

    @Test
    func testAppSettingsStorePersistsCallWatcherConfiguration() async throws {
        let root = makeTemporaryRoot(named: "LorreCallWatcherSettingsTests")
        let store = AppSettingsStore(baseURL: root)

        _ = try await store.saveCallWatcherConfiguration(
            CallWatcherConfiguration(
                isEnabled: true,
                defaultRecordingSource: .systemAudio,
                cooldownSeconds: 120
            )
        )

        let loaded = try await store.load()
        XCTAssertTrue(loaded.callWatcher.isEnabled)
        XCTAssertEqual(loaded.callWatcher.defaultRecordingSource, .systemAudio)
        XCTAssertEqual(loaded.callWatcher.cooldownSeconds, 120)
    }
}
