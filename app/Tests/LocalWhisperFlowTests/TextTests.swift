import Foundation
import Testing
@testable import LocalWhisperFlow

/// Text rules that need no model, microphone or window.
struct TextTests {
    @Test func aReplacementIsNotReplacedAgain() {
        let map = ["my email": "bob@email.com", "email": "e-mail"]
        #expect(DictationTransforms.applyMap("send my email, not an email", map) == "send bob@email.com, not an e-mail")
    }

    @Test func triggersMayStartOrEndWithASymbolOrSpace() {
        #expect(DictationTransforms.applyMap("I like C++ a lot", ["C++": "Swift"]) == "I like Swift a lot")
        #expect(DictationTransforms.applyMap("use alamo now", [" Alamo ": "Ollama"]) == "use Ollama now")
        #expect(DictationTransforms.applyMap("alamode", ["alamo": "Ollama"]) == "alamode")
    }

    /// Whisper writes the spoken command as its own sentence or between commas.
    @Test(arguments: [
        ("Buy milk. New line. Buy eggs.", "Buy milk.\nBuy eggs."),
        ("Buy milk, new line, buy eggs.", "Buy milk\nbuy eggs."),
        ("Done. New paragraph. Next topic.", "Done.\n\nNext topic."),
        ("Groceries: bullet point, milk, bullet point, eggs", "Groceries:\n- milk\n- eggs"),
    ])
    func spokenBreaksTakeTheirPunctuationWithThem(said: String, want: String) {
        #expect(DictationTransforms.applyFormatting(said) == want)
    }

    @Test func repeatedNumbersAreNotStutter() {
        #expect(QuickPolish.apply("the code is seven seven zero zero one") == "The code is seven seven zero zero one")
        #expect(QuickPolish.apply("the the code") == "The code")
    }
}
