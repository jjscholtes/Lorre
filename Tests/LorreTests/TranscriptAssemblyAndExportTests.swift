import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
import Testing
@testable import Lorre

@Suite("TranscriptAssemblyAndExportTests")
struct TranscriptAssemblyAndExportTests {
    @Test
    func testFormattersUseHourFieldsForLongDurations() {
        XCTAssertEqual(Formatters.duration(14_400), "04:00:00")
        XCTAssertEqual(Formatters.timestamp(ms: 14_400_123), "04:00:00.123")
    }

    @Test
    func testMarkdownExporterIncludesSpeakerAndTimestamps() async throws {
        let exporter = MarkdownExportService()
        let session = SessionManifest(
            title: "Export Session",
            status: .ready,
            recordingSource: .systemAudio,
            audioFileName: "audio.m4a",
            transcriptFileName: "transcript.json"
        )
        let transcript = TranscriptDocument(
            sessionId: session.id,
            sourceEngine: "TestEngine",
            segments: [
                TranscriptSegment(startMs: 0, endMs: 1234, text: "First line", speakerId: "S1"),
                TranscriptSegment(startMs: 1500, endMs: 3200, text: "Second line", speakerId: "S2")
            ],
            speakers: [
                SpeakerProfile.defaultProfile(id: "S1"),
                SpeakerProfile.defaultProfile(id: "S2"),
                SpeakerProfile.defaultProfile(id: "UNK")
            ]
        )

        let markdown = exporter.render(session: session, transcript: transcript)
        XCTAssertTrue(markdown.contains("# Export Session"))
        XCTAssertTrue(markdown.contains("- Source: System audio"))
        XCTAssertTrue(markdown.contains("- Audio retained: Yes"))
        XCTAssertTrue(markdown.contains("Speaker S1"))
        XCTAssertTrue(markdown.contains("`00:00.000 - 00:01.234`"))
        XCTAssertTrue(markdown.contains("Second line"))
    }

    @Test
    func testMarkdownExporterEscapesUserControlledMarkdown() {
        let exporter = MarkdownExportService()
        let session = SessionManifest(
            title: "# Heading\n<script>",
            status: .ready,
            audioFileName: "audio.m4a"
        )
        let transcript = TranscriptDocument(
            sessionId: session.id,
            sourceEngine: "TestEngine",
            segments: [
                TranscriptSegment(startMs: 0, endMs: 1000, text: "# not a heading <script>", speakerId: "S1")
            ],
            speakers: [
                SpeakerProfile.defaultProfile(id: "S1")
            ]
        )

        let markdown = exporter.render(session: session, transcript: transcript)
        XCTAssertTrue(markdown.contains("# \\# Heading &lt;script&gt;"))
        XCTAssertTrue(markdown.contains("\\# not a heading &lt;script&gt;"))
    }

    @Test
    func testMarkdownExporterUsesSafeCodeSpanForSpeakerIDsWithBackticks() {
        let exporter = MarkdownExportService()
        let session = SessionManifest(
            title: "Export Session",
            status: .ready,
            audioFileName: "audio.m4a"
        )
        let transcript = TranscriptDocument(
            sessionId: session.id,
            sourceEngine: "TestEngine",
            segments: [
                TranscriptSegment(startMs: 0, endMs: 1000, text: "hello", speakerId: "S`1")
            ],
            speakers: [
                SpeakerProfile(id: "S`1", displayName: "Speaker Backtick", styleVariant: .filled, isUserRenamed: false)
            ]
        )

        let markdown = exporter.render(session: session, transcript: transcript)

        XCTAssertTrue(markdown.contains("### Speaker Backtick (``S`1``)"))
        XCTAssertFalse(markdown.contains("`S\\`1`"))
    }

    @Test
    func testAutomaticExportFileNameBuilderUsesTopicPhraseFromTranscript() {
        let sessionID = UUID()
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 6, hour: 14, minute: 32))!
        let session = SessionManifest(
            id: sessionID,
            title: "Session Jun 6",
            status: .ready,
            recordedAt: now,
            durationSeconds: 42 * 60,
            recordingSource: .microphoneAndSystemAudio,
            audioFileName: "audio.caf",
            transcriptFileName: "transcript.json"
        )
        let transcript = TranscriptDocument(
            sessionId: sessionID,
            languageHint: "nl",
            sourceEngine: "Test",
            segments: [
                TranscriptSegment(
                    startMs: 0,
                    endMs: 4_000,
                    text: "Vandaag bespreken we de onboarding flow, pricing pagina en openstaande bugs.",
                    speakerId: "S1"
                ),
                TranscriptSegment(
                    startMs: 4_000,
                    endMs: 8_000,
                    text: "Daarna pakken we korte vragen.",
                    speakerId: "S2"
                )
            ],
            speakers: [
                .defaultProfile(id: "S1"),
                .defaultProfile(id: "S2")
            ]
        )

        let fileName = AutomaticExportFileNameBuilder.fileName(
            session: session,
            transcript: transcript,
            template: "{date}-{speaker_count}-{smart_title}",
            now: now
        )

        XCTAssertEqual(
            fileName,
            "2026-06-06-2spk-onboarding-flow-pricing-pagina-openstaande-bugs.md"
        )
    }

    @Test
    func testAutomaticExportFileNameBuilderFallsBackToRankedKeywordsAndTemplateTokens() {
        let sessionID = UUID()
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 6, hour: 9, minute: 5))!
        let session = SessionManifest(
            id: sessionID,
            title: "Fallback Session",
            status: .ready,
            recordedAt: now,
            durationSeconds: 75,
            recordingSource: .microphone,
            audioFileName: "audio.caf",
            transcriptFileName: "transcript.json"
        )
        let transcript = TranscriptDocument(
            sessionId: sessionID,
            languageHint: "en",
            sourceEngine: "Test",
            segments: [
                TranscriptSegment(
                    startMs: 0,
                    endMs: 5_000,
                    text: "We need a clean transcript with speaker labels and a quick export.",
                    speakerId: "S1"
                )
            ],
            speakers: [.defaultProfile(id: "S1")]
        )

        let fileName = AutomaticExportFileNameBuilder.fileName(
            session: session,
            transcript: transcript,
            template: "{datetime}-{duration}-{keywords}.md",
            now: now
        )

        XCTAssertEqual(fileName, "2026-06-06-09-05-1m-need-clean-transcript-speaker-labels-quick.md")
    }

    @Test
    func testDiarizationSpeakerLabelNormalizerAvoidsNumericCollisions() {
        XCTAssertEqual(DiarizationSpeakerLabelNormalizer.normalize("0"), "S1")
        XCTAssertEqual(DiarizationSpeakerLabelNormalizer.normalize("1"), "S2")
        XCTAssertEqual(DiarizationSpeakerLabelNormalizer.normalize("2"), "S3")
        XCTAssertEqual(DiarizationSpeakerLabelNormalizer.normalize("S2"), "S2")
        XCTAssertEqual(DiarizationSpeakerLabelNormalizer.normalize(""), "UNK")
    }

    @Test
    func testTranscriptAssemblerAssignsSpeakerByLargestOverlap() {
        let sessionID = UUID()
        let transcription = TranscriptionResult(
            engineName: "TestEngine",
            utterances: [
                TranscriptionUtterance(startMs: 0, endMs: 2200, text: "Alpha", confidence: 0.9),
                TranscriptionUtterance(startMs: 2300, endMs: 5000, text: "Beta", confidence: 0.85)
            ]
        )
        let diarization = DiarizationResult(spans: [
            DiarizationSpan(startMs: 0, endMs: 1200, speakerId: "S1"),
            DiarizationSpan(startMs: 1200, endMs: 2200, speakerId: "S2"),
            DiarizationSpan(startMs: 2300, endMs: 5000, speakerId: "S3")
        ])

        let transcript = TranscriptAssembler.assemble(
            sessionId: sessionID,
            transcription: transcription,
            diarization: diarization
        )

        XCTAssertEqual(transcript.segments.count, 2)
        XCTAssertEqual(transcript.segments[0].speakerId, "S1")
        XCTAssertEqual(transcript.segments[1].speakerId, "S3")
        XCTAssertTrue(transcript.speakers.contains(where: { $0.id == "UNK" }))
    }

    @Test
    func testTranscriptAssemblerCarriesAlternativeDrafts() {
        let sessionID = UUID()
        let alternative = TranscriptAlternative(
            engineName: "MockCohereQualityPass",
            languageCode: "en",
            text: "Cohere read only draft",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            processingSeconds: 1.2
        )
        let transcription = TranscriptionResult(
            engineName: "TestEngine",
            utterances: [
                TranscriptionUtterance(startMs: 0, endMs: 1200, text: "Primary timed row", confidence: 0.91)
            ],
            languageCode: "nl",
            alternatives: [alternative]
        )

        let transcript = TranscriptAssembler.assemble(
            sessionId: sessionID,
            transcription: transcription,
            diarization: nil
        )

        XCTAssertEqual(transcript.segments.map(\.text), ["Primary timed row"])
        XCTAssertEqual(transcript.languageHint, "nl")
        XCTAssertEqual(transcript.alternatives, [alternative])
    }

    @Test
    func testTranscriptAssemblerSplitsSentenceAtSpeakerTransition() {
        let sessionID = UUID()
        let transcription = TranscriptionResult(
            engineName: "TestEngine",
            utterances: [
                TranscriptionUtterance(
                    startMs: 0,
                    endMs: 10_000,
                    text: "Niet heel charismatisch. Geen man voor prachtige tv-toespraak. Nee, want uit een eerste pol kwam al dat 69% zegt hij niet datgene heeft wat een president nodig heeft.",
                    confidence: 0.96
                )
            ]
        )
        let diarization = DiarizationResult(spans: [
            DiarizationSpan(startMs: 0, endMs: 6_400, speakerId: "S1"),
            DiarizationSpan(startMs: 6_400, endMs: 10_000, speakerId: "S2")
        ])

        let transcript = TranscriptAssembler.assemble(
            sessionId: sessionID,
            transcription: transcription,
            diarization: diarization
        )

        XCTAssertGreaterThanOrEqual(transcript.segments.count, 2)
        XCTAssertTrue(transcript.segments.contains(where: {
            $0.speakerId == "S1" && $0.text.localizedCaseInsensitiveContains("tv-toespraak")
        }))
        XCTAssertTrue(transcript.segments.contains(where: {
            $0.speakerId == "S2" && $0.text.localizedCaseInsensitiveContains("Nee, want")
        }))
    }

    @Test
    func testTranscriptAssemblerUsesTokenTimingsToSplitMidSentenceSpeakerChange() {
        let sessionID = UUID()
        let utterance = TranscriptionUtterance(
            startMs: 0,
            endMs: 3_600,
            text: "I think so yeah but actually no that is different",
            confidence: 0.95,
            tokenTimings: [
                TranscriptionTokenTiming(startMs: 0, endMs: 260, text: "I", confidence: 0.98),
                TranscriptionTokenTiming(startMs: 260, endMs: 620, text: " think", confidence: 0.97),
                TranscriptionTokenTiming(startMs: 620, endMs: 920, text: " so", confidence: 0.96),
                TranscriptionTokenTiming(startMs: 920, endMs: 1_260, text: " yeah", confidence: 0.95),
                TranscriptionTokenTiming(startMs: 1_260, endMs: 1_620, text: " but", confidence: 0.94),
                TranscriptionTokenTiming(startMs: 1_620, endMs: 2_240, text: " actually", confidence: 0.93),
                TranscriptionTokenTiming(startMs: 2_240, endMs: 2_560, text: " no", confidence: 0.93),
                TranscriptionTokenTiming(startMs: 2_560, endMs: 3_020, text: " that", confidence: 0.92),
                TranscriptionTokenTiming(startMs: 3_020, endMs: 3_260, text: " is", confidence: 0.92),
                TranscriptionTokenTiming(startMs: 3_260, endMs: 3_600, text: " different", confidence: 0.91)
            ]
        )
        let transcription = TranscriptionResult(engineName: "TestEngine", utterances: [utterance])
        let diarization = DiarizationResult(spans: [
            DiarizationSpan(startMs: 0, endMs: 1_500, speakerId: "S1"),
            DiarizationSpan(startMs: 1_500, endMs: 3_600, speakerId: "S2")
        ])

        let transcript = TranscriptAssembler.assemble(
            sessionId: sessionID,
            transcription: transcription,
            diarization: diarization
        )

        XCTAssertGreaterThanOrEqual(transcript.segments.count, 2)
        XCTAssertTrue(transcript.segments.contains(where: {
            $0.speakerId == "S1" && $0.text.localizedCaseInsensitiveContains("yeah")
        }))
        XCTAssertTrue(transcript.segments.contains(where: {
            $0.speakerId == "S2" && $0.text.localizedCaseInsensitiveContains("actually")
        }))
    }

    @Test
    func testTranscriptAssemblerDoesNotSplitSentenceOnWeakMidUtteranceSpeakerBlip() {
        let sessionID = UUID()
        let utterance = TranscriptionUtterance(
            startMs: 0,
            endMs: 3_600,
            text: "I think so yeah but actually no that is different",
            confidence: 0.95,
            tokenTimings: [
                TranscriptionTokenTiming(startMs: 0, endMs: 260, text: "I", confidence: 0.98),
                TranscriptionTokenTiming(startMs: 260, endMs: 620, text: " think", confidence: 0.97),
                TranscriptionTokenTiming(startMs: 620, endMs: 920, text: " so", confidence: 0.96),
                TranscriptionTokenTiming(startMs: 920, endMs: 1_260, text: " yeah", confidence: 0.95),
                TranscriptionTokenTiming(startMs: 1_260, endMs: 1_620, text: " but", confidence: 0.94),
                TranscriptionTokenTiming(startMs: 1_620, endMs: 2_240, text: " actually", confidence: 0.93),
                TranscriptionTokenTiming(startMs: 2_240, endMs: 2_560, text: " no", confidence: 0.93),
                TranscriptionTokenTiming(startMs: 2_560, endMs: 3_020, text: " that", confidence: 0.92),
                TranscriptionTokenTiming(startMs: 3_020, endMs: 3_260, text: " is", confidence: 0.92),
                TranscriptionTokenTiming(startMs: 3_260, endMs: 3_600, text: " different", confidence: 0.91)
            ]
        )
        let transcription = TranscriptionResult(engineName: "TestEngine", utterances: [utterance])
        let diarization = DiarizationResult(spans: [
            DiarizationSpan(startMs: 0, endMs: 1_680, speakerId: "S1"),
            DiarizationSpan(startMs: 1_680, endMs: 1_860, speakerId: "S2"),
            DiarizationSpan(startMs: 1_860, endMs: 3_600, speakerId: "S1")
        ])

        let transcript = TranscriptAssembler.assemble(
            sessionId: sessionID,
            transcription: transcription,
            diarization: diarization
        )

        XCTAssertEqual(transcript.segments.count, 1)
        XCTAssertEqual(transcript.segments[0].speakerId, "S1")
        XCTAssertTrue(transcript.segments[0].text.localizedCaseInsensitiveContains("actually no that is different"))
    }

    @Test
    func testVocabularyBoostingSimpleFormatParserNormalizesRuntimeTerms() {
        let configuration = VocabularyBoostingConfiguration(
            isEnabled: true,
            simpleFormatTerms: """
            # Domain terms
              Lorre: lore, lora,

            FluidAudio
            : ignored
            """
        )

        XCTAssertEqual(
            configuration.simpleFormatEntries,
            [
                VocabularyBoostingEntry(term: "Lorre", aliases: ["lore", "lora"]),
                VocabularyBoostingEntry(term: "FluidAudio", aliases: [])
            ]
        )
        XCTAssertEqual(configuration.runtimeSimpleFormatTerms, "Lorre: lore, lora\nFluidAudio")
    }

    @Test
    func testTranscriptTextNormalizationSupportNormalizesSegmentTextPreservingMetadata() {
        let sessionID = UUID()
        let original = TranscriptDocument(
            sessionId: sessionID,
            sourceEngine: "TestEngine",
            segments: [
                TranscriptSegment(
                    startMs: 0,
                    endMs: 1200,
                    text: "two hundred dollars",
                    speakerId: "S1",
                    sourceSpeakerId: "S1",
                    confidence: 0.92
                ),
                TranscriptSegment(
                    startMs: 1200,
                    endMs: 2200,
                    text: "plain text",
                    speakerId: "S2",
                    sourceSpeakerId: "S2",
                    confidence: 0.88
                )
            ],
            speakers: [.defaultProfile(id: "S1"), .defaultProfile(id: "S2")]
        )

        let normalized = TranscriptTextNormalizationSupport.normalize(original) { text in
            switch text {
            case "two hundred dollars":
                return "$200"
            default:
                return text
            }
        }

        XCTAssertEqual(normalized.sessionId, original.sessionId)
        XCTAssertEqual(normalized.sourceEngine, original.sourceEngine)
        XCTAssertEqual(normalized.segments[0].text, "$200")
        XCTAssertEqual(normalized.segments[0].startMs, original.segments[0].startMs)
        XCTAssertEqual(normalized.segments[0].endMs, original.segments[0].endMs)
        XCTAssertEqual(normalized.segments[0].speakerId, original.segments[0].speakerId)
        XCTAssertEqual(normalized.segments[0].confidence, original.segments[0].confidence)
        XCTAssertEqual(normalized.segments[1].text, "plain text")
    }

    @Test
    func testTranscriptTextNormalizationSupportIgnoresEmptyNormalizerOutput() {
        let original = TranscriptDocument(
            sessionId: UUID(),
            sourceEngine: "TestEngine",
            segments: [
                TranscriptSegment(startMs: 0, endMs: 1000, text: "keep me", speakerId: "S1")
            ],
            speakers: [.defaultProfile(id: "S1")]
        )

        let normalized = TranscriptTextNormalizationSupport.normalize(original) { _ in
            "   "
        }

        XCTAssertEqual(normalized, original)
    }

    @Test
    func testTranscriptAssemblerPreservesRelabeledSpeakerAndSourceSpeakerID() {
        let sessionID = UUID()
        let transcription = TranscriptionResult(
            engineName: "TestEngine",
            utterances: [
                TranscriptionUtterance(startMs: 0, endMs: 2_000, text: "Hello there", confidence: 0.95)
            ]
        )
        let diarization = DiarizationResult(
            spans: [
                DiarizationSpan(startMs: 0, endMs: 2_000, speakerId: "K1", sourceSpeakerId: "S2")
            ],
            speakerProfiles: [
                SpeakerProfile(
                    id: "K1",
                    displayName: "Alice",
                    styleVariant: .outline,
                    isUserRenamed: true
                )
            ]
        )

        let transcript = TranscriptAssembler.assemble(
            sessionId: sessionID,
            transcription: transcription,
            diarization: diarization
        )

        XCTAssertEqual(transcript.segments.count, 1)
        XCTAssertEqual(transcript.segments[0].speakerId, "K1")
        XCTAssertEqual(transcript.segments[0].sourceSpeakerId, "S2")
        XCTAssertEqual(transcript.speaker(for: "K1").safeDisplayName, "Alice")
    }

    @Test
    func testDiarizationSpeakerCountHintPresetsIncludeExactOne() {
        XCTAssertTrue(DiarizationSpeakerCountHint.tuningPresets.contains(.exact(1)))
    }

    @Test
    func testDiarizationResultCollapsesToDominantSpeakerWhenExactOneIsRequested() {
        let diarization = DiarizationResult(
            spans: [
                DiarizationSpan(startMs: 0, endMs: 9_840, speakerId: "S5"),
                DiarizationSpan(startMs: 9_840, endMs: 12_112, speakerId: "S5"),
                DiarizationSpan(startMs: 19_200, endMs: 19_600, speakerId: "S7"),
                DiarizationSpan(startMs: 19_600, endMs: 21_040, speakerId: "S3"),
                DiarizationSpan(startMs: 21_040, endMs: 22_080, speakerId: "S6"),
                DiarizationSpan(startMs: 22_080, endMs: 23_119, speakerId: "S3")
            ],
            speakerProfiles: [
                SpeakerProfile.defaultProfile(id: "S3"),
                SpeakerProfile.defaultProfile(id: "S5"),
                SpeakerProfile.defaultProfile(id: "S6"),
                SpeakerProfile.defaultProfile(id: "S7")
            ]
        )

        let collapsed = diarization.applyingSpeakerCountHint(.exact(1))

        XCTAssertEqual(Set(collapsed.spans.map(\.speakerId)), ["S5"])
        XCTAssertEqual(collapsed.spans[0].sourceSpeakerId, "S5")
        XCTAssertEqual(collapsed.spans[2].sourceSpeakerId, "S7")
        XCTAssertEqual(collapsed.spans[3].sourceSpeakerId, "S3")
        XCTAssertEqual(collapsed.speakerProfiles.map(\.id), ["S5"])
    }
}
