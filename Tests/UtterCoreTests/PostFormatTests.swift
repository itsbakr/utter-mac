import Foundation
import Testing
@testable import UtterCore

@Suite struct PostFormatTests {
    @Test func terminalOutputIsOneLine() {
        let text = "Fix the build.\nThen run the tests\nand push."
        #expect(PostFormat.apply(text, style: .code, traits: .terminal, spokenNewLine: false)
                == "Fix the build. Then run the tests, and push.")
        #expect(PostFormat.apply("Steps:\n- build\n- test", style: .code, traits: .terminal, spokenNewLine: false)
                == "Steps: build, test")
        #expect(PostFormat.apply("Do this:\n1. Build\n2. Test", style: .code, traits: .terminal, spokenNewLine: false)
                == "Do this: 1. Build, 2. Test")
    }

    @Test func spokenNewLineKeepsLinesInTerminals() {
        let text = "First line\nSecond line"
        #expect(PostFormat.apply(text, style: .code, traits: .terminal, spokenNewLine: true) == text)
        #expect(PostFormat.apply(text, style: .code, traits: .codeEditor, spokenNewLine: false) == text)
    }

    @Test func chatDropsTheFinalPeriodOfOneSentence() {
        func chat(_ text: String) -> String { PostFormat.apply(text, style: .chat, traits: [], spokenNewLine: false) }
        #expect(chat("Sounds good, I'll push it tonight.") == "Sounds good, I'll push it tonight")
        #expect(chat("Sounds good. See you tomorrow.") == "Sounds good. See you tomorrow.")
        #expect(chat("Is it ready?") == "Is it ready?")
        #expect(chat("Wow!") == "Wow!")
        #expect(chat("Let me think...") == "Let me think...")
        #expect(chat("See you at 10 a.m.") == "See you at 10 a.m.")
        #expect(chat("Line one.\nLine two.") == "Line one.\nLine two.")
        #expect(chat("Version 1.2 ships today.") == "Version 1.2 ships today")
    }

    @Test func otherStylesAreUnchanged() {
        #expect(PostFormat.apply(" Sounds good. ", style: .general, traits: .electron, spokenNewLine: false) == "Sounds good.")
        #expect(PostFormat.apply("Hi James,\n\nThanks.", style: .email, traits: [], spokenNewLine: false)
                == "Hi James,\n\nThanks.")
    }
}
