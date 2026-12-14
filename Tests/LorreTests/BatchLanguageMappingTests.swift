import Testing
@testable import Lorre

#if canImport(FluidAudio)
import FluidAudio

@Suite("BatchLanguageMappingTests")
struct BatchLanguageMappingTests {

    @Test
    func testEverySupportedLanguageHasParakeetHint() {
        for code in BatchTranscriptionConfiguration.supportedLanguageCodes {
            let language = FluidAudioTranscriptionService.parakeetLanguage(for: code)
            XCTAssertEqual(language?.rawValue, code)
        }
    }

    @Test
    func testEverySupportedLanguageHasCohereLanguage() {
        for code in BatchTranscriptionConfiguration.supportedLanguageCodes {
            let language = FluidAudioTranscriptionService.cohereLanguage(for: code)
            XCTAssertEqual(language?.rawValue, code)
        }
    }

    @Test
    func testDutchMapsToDutchHint() {
        XCTAssertEqual(FluidAudioTranscriptionService.parakeetLanguage(for: " NL "), .dutch)
        XCTAssertEqual(FluidAudioTranscriptionService.cohereLanguage(for: "nl"), .dutch)
    }

    @Test
    func testBatchModesMapToExpectedParakeetModels() {
        XCTAssertEqual(FluidAudioTranscriptionService.asrModelVersion(for: .parakeetV2English), .v2)
        XCTAssertEqual(FluidAudioTranscriptionService.asrModelVersion(for: .parakeetV3), .v3)
        XCTAssertEqual(FluidAudioTranscriptionService.asrModelVersion(for: .parakeetV3WithCohereQualityPass), .v3)
        XCTAssertEqual(FluidAudioTranscriptionService.asrModelVersion(for: .parakeetUltra), .ultra)
    }

    @Test
    func testDecodeTimeCustomVocabularyAppliesToV3FamilyModesOnly() {
        let config = VocabularyBoostingConfiguration(
            isEnabled: true,
            simpleFormatTerms: "Scholtes: scholtis, scholte\nFluidAudio"
        )

        for mode in [BatchTranscriptionMode.parakeetV3, .parakeetUltra, .parakeetV3WithCohereQualityPass] {
            let terms = FluidAudioTranscriptionService.decodeTimeCustomVocabularyTerms(for: config, mode: mode)
            XCTAssertEqual(terms.count, 2)
            XCTAssertEqual(terms[0].text, "Scholtes")
            XCTAssertEqual(terms[0].aliases, ["scholtis", "scholte"])
            XCTAssertEqual(terms[1].text, "FluidAudio")
            XCTAssertNil(terms[1].aliases)
        }

        XCTAssertTrue(
            FluidAudioTranscriptionService.decodeTimeCustomVocabularyTerms(
                for: config,
                mode: .parakeetV2English
            ).isEmpty
        )
        XCTAssertTrue(
            FluidAudioTranscriptionService.decodeTimeCustomVocabularyTerms(
                for: VocabularyBoostingConfiguration(isEnabled: false, simpleFormatTerms: "Scholtes"),
                mode: .parakeetUltra
            ).isEmpty
        )
    }
}
#endif
