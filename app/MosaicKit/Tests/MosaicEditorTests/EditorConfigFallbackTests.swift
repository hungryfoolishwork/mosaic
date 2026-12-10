import Foundation
import Testing

@testable import MosaicEditor

/// Under `swift test` the grammar packages' query bundles resolve
/// through `Bundle.main` — the test runner — so kinds without vendored
/// queries can't load a grammar here. That's the failure the editor
/// must survive: a config still comes back, just without a language.
@Suite struct EditorConfigFallbackTests {

    @Test func missingGrammarFallsBackToPlainText() {
        // Every kind constructs; none traps. A kind whose grammar loads
        // gets a language, one whose grammar doesn't gets nil, and the
        // rest of the config is intact either way.
        for kind in DocumentKind.allCases {
            let config = EditorConfig(kind: kind)
            #expect(config.typingRules.count == kind.typingRules.count)
            if config.language == nil {
                #expect(config.outlineQuery == nil)
            }
        }
        #expect(EditorConfig(kind: .plaintext).language == nil)
    }

    @Test func failedGrammarIsNotRetriedPerConfig() {
        // The cache remembers a failure like a result: building the same
        // kind again is a lookup, not a second compile attempt.
        let clock = ContinuousClock()
        _ = EditorConfig(kind: .swift)
        let elapsed = clock.measure { _ = EditorConfig(kind: .swift) }
        #expect(elapsed < .milliseconds(50))
    }
}
