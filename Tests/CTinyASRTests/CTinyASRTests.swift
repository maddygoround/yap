import Testing
import CTinyASR

@Suite
struct CTinyASRTests {
    @Test
    func versionMatchesExpectedV10() {
        #expect(tinyasr_version() == 10)
    }

    @Test
    func nullSafetyMatchesHeaderContract() {
        #expect(tinyasr_chunk_ms(nil) == 0)
        #expect(tinyasr_lang_count(nil) == 0)
        #expect(tinyasr_lang(nil, 0) == nil)
    }
}
